import Foundation
import Testing
import SwiftOfficeCore
@testable import SwiftOfficeRender
@testable import SwiftPPTX

@Suite("Codec, Geometry, ChartML, Validator Hardening & Presentation Fidelity")
struct HardeningAndPresentationFidelityTests {

    @Test("JPEGCodec rejects Kraft-overflowing DHT tables and transforms EXIF orientation 1..8")
    func jpegMalformedDHTAndExifOrientationHardening() throws {
        let baseJPEG = try JPEGCodec.encodeRGBA(
            width: 2, height: 1,
            rgba: [255, 0, 0, 255, 0, 0, 255, 255],
            quality: 0.95
        )

        // Inject APP1 Exif\0\0 (MM big-endian, IFD0 tag 0x0112 Orientation = 6 -> 90 CW, swapping 2x1 to 1x2)
        let exifPayload: [UInt8] = [
            0x45, 0x78, 0x69, 0x66, 0x00, 0x00,
            0x4D, 0x4D, 0x00, 0x2A, 0x00, 0x00, 0x00, 0x08,
            0x00, 0x01,
            0x01, 0x12, 0x00, 0x03, 0x00, 0x00, 0x00, 0x01, 0x00, 0x06, 0x00, 0x00,
            0x00, 0x00, 0x00, 0x00
        ]
        let app1Len = UInt16(exifPayload.count + 2)
        var exifJPEG = [UInt8](baseJPEG.prefix(2))
        exifJPEG.append(contentsOf: [0xFF, 0xE1, UInt8(app1Len >> 8), UInt8(app1Len & 0xFF)])
        exifJPEG.append(contentsOf: exifPayload)
        exifJPEG.append(contentsOf: baseJPEG.dropFirst(2))

        let orientedMeta = try ImageAsset(data: Data(exifJPEG)).inspectMetadata()
        #expect(orientedMeta.exifOrientation == 6)

        let decodedExif = try JPEGCodec.decodeToRGBA(Data(exifJPEG))
        #expect(decodedExif.width == 1 && decodedExif.height == 2)

        // Inject crafted DHT with 3 1-bit Huffman codes (violates ITU-T.81 Kraft inequality: 3 > 2)
        var badDHT: [UInt8] = [0xFF, 0xD8, 0xFF, 0xC4, 0x00, 0x16, 0x00]
        badDHT.append(3)
        badDHT.append(contentsOf: [UInt8](repeating: 0, count: 15))
        badDHT.append(contentsOf: [0x01, 0x02, 0x03])
        badDHT.append(contentsOf: baseJPEG.dropFirst(2))

        #expect(throws: OfficeError.self) {
            _ = try JPEGCodec.decodeToRGBA(Data(badDHT))
        }
    }

    @Test("PNGCodec enforces IHDR-first ordering, mandatory IEND, and critical chunk CRC-32")
    func pngCriticalChunkOrderIENDAndCRC32Hardening() throws {
        let validPNG = try PNGCodec.encodeRGBA(
            width: 2, height: 2,
            rgba: [UInt8](repeating: 180, count: 16)
        )
        let decoded = try PNGCodec.decode(validPNG)
        #expect(decoded.width == 2 && decoded.height == 2)

        var badCRC = [UInt8](validPNG)
        badCRC[31] ^= 0xFF
        #expect(throws: OfficeError.self) {
            _ = try PNGCodec.decode(Data(badCRC))
        }

        let noIEND = Data(validPNG.dropLast(12))
        #expect(throws: OfficeError.self) {
            _ = try PNGCodec.decode(noIEND)
        }

        var nonFirstIHDR = [UInt8](validPNG.prefix(8))
        nonFirstIHDR.append(contentsOf: [0, 0, 0, 0, 0x74, 0x45, 0x58, 0x74, 0, 0, 0, 0])
        nonFirstIHDR.append(contentsOf: validPNG.dropFirst(8))
        #expect(throws: OfficeError.self) {
            _ = try PNGCodec.decode(Data(nonFirstIHDR))
        }
    }

    @Test("Dash guard-band clipper prevents extreme-coordinate hangs and custGeom evaluates omitted path w/h in shape EMU")
    func extremeCoordinateDashGuardBandAndCustomGeometryEMUScaling() throws {
        let hugeDashSlide = Slide(layout: .blank, background: .solid(.white)) {
            Connector(
                from: OfficePoint(x: .pt(-2_147_000_000), y: .pt(-2_147_000_000)),
                to: OfficePoint(x: .pt(2_147_000_000), y: .pt(2_147_000_000)),
                stroke: OfficeStrokeStyle(width: .pt(2), color: .rgb(220, 38, 38), dash: .dash)
            )
        }
        let deck = Presentation(slideSize: OfficeSize(width: .pt(160), height: .pt(90)), slides: [hugeDashSlide])
        let canvas = try deck.page(at: 0).softwareRasterize(scale: 0.5)
        #expect(canvas.width == 80 && canvas.height == 45)

        let custXML = """
        <a:custGeom xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main">
          <a:avLst/>
          <a:gdLst>
            <a:gd name="halfW" fmla="*/ w 1 2"/>
          </a:gdLst>
          <a:ahLst/>
          <a:cxnLst/>
          <a:rect l="0" t="0" r="r" b="b"/>
          <a:pathLst>
            <a:path>
              <a:moveTo><a:pt x="0" y="0"/></a:moveTo>
              <a:lnTo><a:pt x="halfW" y="0"/></a:lnTo>
              <a:lnTo><a:pt x="halfW" y="h"/></a:lnTo>
              <a:close/>
            </a:path>
          </a:pathLst>
        </a:custGeom>
        """
        let custDoc = try XMLTreeParser.parse(Data(custXML.utf8), partName: "cust.xml")
        let parsedGeom = try CustomGeometry(xmlElement: custDoc.root)
        let subpaths = parsedGeom.resolve(width: 200, height: 100)
        #expect(subpaths.count == 1)
        let pts: [ResolvedPoint] = subpaths[0].operations.compactMap { op in
            switch op {
            case .moveTo(let p), .lineTo(let p): return p
            case .quadTo(_, let p), .cubicTo(_, _, let p): return p
            case .close: return nil
            }
        }
        let maxX = pts.map(\.x).max() ?? 0
        let maxY = pts.map(\.y).max() ?? 0
        #expect(abs(maxX - 100.0) < 0.5)
        #expect(abs(maxY - 100.0) < 0.5)
    }

    @Test("A font size outside the allowed range neither stops the program nor reaches the page", arguments: [
        ("99999999999999999999999", 4_000.0), ("1e308", 4_000), ("-1800", 1), ("INF", nil), ("NaN", nil)
    ] as [(String, Double?)])
    func fontSizesOutsideTheRange(written: String, read: Double?) throws {
        let xml = "<a:rPr xmlns:a=\"http://schemas.openxmlformats.org/drawingml/2006/main\" sz=\"\(written)\"/>"
        let element = try XMLTreeParser.parse(Data(xml.utf8), partName: "run.xml").root
        #expect(PackageReader.parseRunProperties(element) { _ in nil }.0.fontSize == read)

        let size = try #require(Double(written))
        var body = TextBody("Text")
        body.paragraphs[0].runs[0].style.fontSize = size
        let box = TextBox(body, frame: OfficeFrame(x: .pt(10), y: .pt(10), width: .pt(100), height: .pt(40)))
        let deck = Presentation(slides: [Slide(layout: .blank) { box }])
        _ = deck.validate()
        #expect(try !deck.page(at: 0).export(.svg).isEmpty)
        #expect(try !deck.page(at: 0).export(.pdf).isEmpty)
    }

    @Test("All 190 ECMA-376 preset colors, extended preset shapes, EMF/WMF metafiles, and upright flipped SVG text")
    func allECMA376PresetsColorsMetafilesAndUprightFlippedText() throws {
        #expect(Theme.ecma376PresetColors.count >= 190)
        #expect(Theme.office.resolveColor(.preset("rebeccaPurple")) != nil)
        #expect(Theme.office.resolveColor(.preset("cornflowerBlue")) != nil)
        #expect(Theme.office.resolveColor(.preset("medAquamarine")) != nil)

        let newPresets = [
            "mathPlus", "mathMinus", "mathMultiply", "mathDivide", "mathEqual", "mathNotEqual",
            "corner", "diagStripe", "chord", "arc", "blockArc", "plaque", "frame", "halfFrame", "lShape",
            "actionButtonBackPrevious", "actionButtonForwardNext", "actionButtonHome",
            "actionButtonInformation", "actionButtonReturn", "actionButtonDocument",
            "actionButtonSound", "actionButtonMovie", "actionButtonBlank",
            "actionButtonBeginning", "actionButtonEnd", "actionButtonHelp", "gear6", "gear9", "funnel"
        ]
        for name in newPresets {
            let preset = try #require(DrawingMLPresetShape(rawValue: name))
            #expect(!preset.resolveSubpaths(width: 120, height: 90, adjustValues: [:]).isEmpty)
        }

        var wmf = [UInt8](repeating: 0, count: 40)
        wmf[0] = 0xD7; wmf[1] = 0xCD; wmf[2] = 0xC6; wmf[3] = 0x9A
        wmf[10] = 0x64; wmf[12] = 0x50; wmf[14] = 0x48; wmf[22] = 1; wmf[26] = 9
        let wmfMeta = try ImageAsset(data: Data(wmf)).inspectMetadata()
        #expect(wmfMeta.format == .wmf && wmfMeta.format.isNativelyEmbeddable)

        var emf = [UInt8](repeating: 0, count: 88)
        emf[0] = 1; emf[16] = 120; emf[20] = 90
        emf[40] = 0x20; emf[41] = 0x45; emf[42] = 0x4D; emf[43] = 0x46
        emf[48] = 88
        let emfMeta = try ImageAsset(data: Data(emf)).inspectMetadata()
        #expect(emfMeta.format == .emf && emfMeta.format.isNativelyEmbeddable)

        let flippedDeck = Presentation {
            Slide(layout: .blank) {
                AutoShape(
                    .rectangle, frame: .pt(x: 50, y: 50, width: 200, height: 80),
                    fill: .solid(.rgb(30, 64, 175)), text: "Upright",
                    isFlippedHorizontally: true, isFlippedVertically: true
                )
            }
        }
        let svg = String(decoding: try flippedDeck.export(.svg), as: UTF8.self)
        #expect(svg.contains("Upright"))
        let svgDoc = try XMLTreeParser.parse(Data(svg.utf8), partName: "flipped.svg")
        func hasNegativeScaleOnTextAncestors(_ node: SwiftOfficeCore.XMLElement, ancestorNegative: Bool) -> Bool {
            let tf = node.attribute(localName: "transform") ?? ""
            let isNeg = ancestorNegative || tf.contains("scale(-1")
            if node.localName == "text" {
                return isNeg
            }
            return node.elementChildren.contains { hasNegativeScaleOnTextAncestors($0, ancestorNegative: isNeg) }
        }
        #expect(!hasNegativeScaleOnTextAncestors(svgDoc.root, ancestorNegative: false))
    }

    @Test("Secondary value axis scaling & round-trip, unsafe URI rejection, and XY scatter/bubble empty-categories validation")
    func secondaryChartAxisCrossesUnsafeHyperlinksAndXYScatterValidation() throws {
        let comboChart = OfficeChart(
            .columnClustered,
            title: "Revenue vs Margin",
            categories: ["Q1", "Q2"],
            series: [
                ChartSeries(name: "Revenue", values: [1_000, 1_500]),
                ChartSeries(name: "MarginPct", values: [12, 18], usesSecondaryAxis: true)
            ],
            primaryAxisCrosses: .min,
            secondaryAxisCrosses: .max,
            secondaryAxisCrossesAt: 25
        )
        let chartDeck = Presentation {
            Slide(layout: .titleOnly, title: "Combo") {
                ChartElement(comboChart, frame: .inches(x: 1, y: 1.5, width: 8, height: 4), altText: "Combo chart")
            }
        }
        let reloadedDeck = try Presentation(data: try chartDeck.data())
        if case .chart(let chEl) = reloadedDeck.slides[0].elements.first {
            #expect(chEl.chart.series.count == 2)
            #expect(chEl.chart.series[1].usesSecondaryAxis)
            #expect(chEl.chart.primaryAxisCrosses == .min)
            #expect(chEl.chart.secondaryAxisCrosses == .max)
            #expect(chEl.chart.secondaryAxisCrossesAt == 25)
        } else {
            Issue.record("Expected reloaded ChartElement")
        }
        let svg = String(decoding: try reloadedDeck.export(.svg), as: UTF8.self)
        #expect(svg.contains("18"))

        let unsafeURIs = [
            "file:///etc/passwd", "\\\\attacker\\share\\p", "//attacker/share",
            "smb://attacker/share", "javascript:alert(1)", "vbscript:msgbox(1)",
            "data:text/html,<h1>x</h1>", "ms-msdt:/id PCWDiagnostic"
        ]
        for bad in unsafeURIs {
            #expect(LinkSafety.exportAddress(bad) == nil)
            let d = Presentation {
                Slide(layout: .titleOnly, title: "Link Check") {
                    TextBox(
                        TextBody(paragraphs: [TextParagraph("Bad", hyperlink: .url(bad))]),
                        frame: .inches(x: 1, y: 2, width: 4, height: 1)
                    )
                }
            }
            #expect(d.validate().issues.contains { $0.code == "PPTX_UNSAFE_HYPERLINK" && $0.severity == .warning })
        }
        #expect(LinkSafety.exportAddress("https://example.com/report") != nil)
        #expect(LinkSafety.exportAddress("mailto:security@example.com") != nil)

        let empty = OfficeChart(.columnClustered, categories: [], series: [])
        let emptyDeck = Presentation {
            Slide { ChartElement(empty, frame: .inches(x: 1, y: 1, width: 4, height: 2)) }
        }
        #expect(emptyDeck.validate().issues.contains { $0.code == "PPTX_CHART_EMPTY" && $0.severity == .warning })

        let xyChart = OfficeChart(
            .bubble, title: "XY", categories: [],
            series: [ChartSeries(name: "Clusters", values: [10, 20], xValues: [1.5, 3.0], bubbleSizes: [5, 12])]
        )
        let xyDeck = Presentation {
            Slide(layout: .titleOnly, title: "XY Plot") {
                ChartElement(xyChart, frame: .inches(x: 1, y: 1.5, width: 6, height: 4), altText: "Bubble plot")
            }
        }
        let xyReport = xyDeck.validate()
        #expect(!xyReport.hasErrors)
        #expect(!xyReport.issues.contains { $0.code == "PPTX_CHART_SERIES_LENGTH" })
    }

    @Test("Presentation.append(contentsOf:) deduplicates SlideIDs, remaps internal hyperlinks, and merges preserved layouts/masters")
    func presentationAppendPreservesLayoutsMediaAndRemapsSlideIDs() throws {
        let rawA = Presentation(theme: .office) {
            Slide(layout: .titleOnly, title: "Deck A", background: .solid(.rgb(240, 249, 255)))
        }
        let rawB = Presentation(theme: Theme(name: "CustomB", palette: ThemePalette(accent1: .rgb(220, 38, 38)))) {
            Slide(layout: .titleOnly, title: "Deck B1") {
                TextBox(
                    TextBody(paragraphs: [TextParagraph("Jump B2", hyperlink: .slide(SlideID("slide-257")))]),
                    frame: .inches(x: 1, y: 2, width: 4, height: 1)
                )
            }
            Slide(layout: .titleOnly, title: "Deck B2")
        }

        var loadedA = try Presentation(data: try rawA.data())
        let loadedB = try Presentation(data: try rawB.data())
        #expect(loadedA.slides[0].id == SlideID("slide-256"))
        #expect(loadedB.slides[0].id == SlideID("slide-256"))

        loadedA.appendSlides(of: loadedB)
        #expect(loadedA.slides.count == 3)
        let report = loadedA.validate()
        #expect(!report.hasErrors)

        let roundTripped = try Presentation(data: try loadedA.data())
        #expect(roundTripped.slides.count == 3)
        #expect(!roundTripped.validate().hasErrors)
        if case .textBox(let tb) = roundTripped.slides[1].elements.first {
            let link = tb.hyperlink ?? tb.text.paragraphs.first?.runs.first?.hyperlink
            #expect(link == .slide(roundTripped.slides[2].id))
        }
    }

    @Test("Video and audio PictureMedia round-trips embedded binary, a:videoFile/a:audioFile, p14:media, and ppaction://media")
    func videoAndAudioPictureMediaRoundTrip() throws {
        let posterPNG = try PNGCodec.encodeRGBA(width: 2, height: 2, rgba: [UInt8](repeating: 120, count: 16))
        let posterAsset = ImageAsset(data: posterPNG, formatHint: .png, suggestedFileName: "poster.png")
        let mp4Header: [UInt8] = [0x00, 0x00, 0x00, 0x18, 0x66, 0x74, 0x79, 0x70, 0x6D, 0x70, 0x34, 0x32]
        let fakeMP4 = Data(mp4Header + [UInt8](repeating: 0x42, count: 16))
        let videoMedia = PictureMedia(
            kind: .video, data: fakeMP4, suggestedFileName: "demo.mp4", contentType: "video/mp4"
        )
        let audioMedia = PictureMedia(
            kind: .audio, externalTarget: "https://example.com/narration.mp3",
            hasStandardMediaTag: true, hasP14MediaExtension: false, hasMediaClickAction: true
        )

        let deck = Presentation {
            Slide(layout: .titleOnly, title: "Media Slide") {
                Picture(
                    posterAsset, frame: .inches(x: 1, y: 1.5, width: 4, height: 3),
                    altText: "Demo clip", media: videoMedia, shapeID: 77
                )
                Picture(
                    posterAsset, frame: .inches(x: 6, y: 1.5, width: 2, height: 2),
                    altText: "Voiceover", media: audioMedia, shapeID: 88
                )
            }
        }

        let archiveBytes = try deck.data()
        let pkg = try OPCPackage(data: archiveBytes)
        #expect(pkg.partPaths.contains { $0.hasPrefix("/ppt/media/") && $0.hasSuffix(".mp4") })

        let reloaded = try Presentation(data: archiveBytes)
        let pics = reloaded.slides[0].elements.compactMap { el -> Picture? in
            if case .picture(let p) = el { return p }
            return nil
        }
        #expect(pics.count == 2)
        #expect(pics[0].shapeID == 77)
        #expect(pics[0].media?.kind == .video)
        #expect(pics[0].media?.data == fakeMP4)
        #expect(pics[0].media?.hasP14MediaExtension == true)
        #expect(pics[0].media?.hasMediaClickAction == true)
        #expect(pics[1].shapeID == 88)
        #expect(pics[1].media?.kind == .audio)
        #expect(pics[1].media?.externalTarget == "https://example.com/narration.mp3")
    }

    @Test("cNvPr[@id] shapeID for p:timing, p:clrMapOvr overrideClrMapping, and slide -> layout -> master background cascade")
    func shapeIDTimingClrMapOvrAndLayoutBackgroundCascade() throws {
        let baseDeck = Presentation {
            Slide(layout: .blank) {
                AutoShape(
                    .rectangle,
                    frame: .inches(x: 1, y: 1, width: 3, height: 2),
                    fill: .solid(.rgb(30, 64, 175)),
                    name: "AnimatedBox",
                    shapeID: 42
                )
                AutoShape(
                    .ellipse,
                    frame: .inches(x: 5, y: 1, width: 2, height: 2),
                    fill: .solid(.rgb(16, 185, 129)),
                    name: "NewAutoID"
                )
            }
        }
        var pkg = try OPCPackage(data: try baseDeck.data())

        let bgPrefix = "<p:bg xmlns:p=\"\(OPCNamespaces.presentationML)\" xmlns:a=\"\(OPCNamespaces.drawingML)\">"
        if var masterDoc = try pkg.xmlPart("/ppt/slideMasters/slideMaster1.xml"),
           var cSld = masterDoc.root.firstChild(localName: "cSld") {
            let masterBgXML = bgPrefix
                + "<p:bgPr><a:solidFill><a:srgbClr val=\"FF0000\"/></a:solidFill><a:effectLst/></p:bgPr></p:bg>"
            let masterBg = try XMLTreeParser.parse(Data(masterBgXML.utf8), partName: "bg").root
            cSld.children.insert(.element(masterBg), at: 0)
            masterDoc.root.children[0] = .element(cSld)
            try pkg.setXMLPart(
                "/ppt/slideMasters/slideMaster1.xml",
                contentType: OPCContentTypes.slideMaster,
                document: masterDoc
            )
        }
        if var layoutDoc = try pkg.xmlPart("/ppt/slideLayouts/slideLayout7.xml"),
           var cSld = layoutDoc.root.firstChild(localName: "cSld") {
            let layoutBgXML = bgPrefix
                + "<p:bgPr><a:solidFill><a:srgbClr val=\"0000FF\"/></a:solidFill><a:effectLst/></p:bgPr></p:bg>"
            let layoutBg = try XMLTreeParser.parse(Data(layoutBgXML.utf8), partName: "bg").root
            cSld.children.insert(.element(layoutBg), at: 0)
            layoutDoc.root.children[0] = .element(cSld)
            try pkg.setXMLPart(
                "/ppt/slideLayouts/slideLayout7.xml",
                contentType: OPCContentTypes.slideLayout,
                document: layoutDoc
            )
        }
        if let slideBytes = pkg.partData("/ppt/slides/slide1.xml"),
           var slideXML = String(data: slideBytes, encoding: .utf8) {
            let overrideClr = "<a:overrideClrMapping bg1=\"dk1\" tx1=\"lt1\" bg2=\"dk2\" tx2=\"lt2\" "
                + "accent1=\"accent1\" accent2=\"accent2\" accent3=\"accent3\" accent4=\"accent4\" "
                + "accent5=\"accent5\" accent6=\"accent6\" hlink=\"hlink\" folHlink=\"folHlink\"/>"
            slideXML = slideXML.replacingOccurrences(of: "<a:masterClrMapping/>", with: overrideClr)
            let timingXML = "<p:timing><p:tnLst><p:par><p:cTn id=\"1\" dur=\"indefinite\"><p:childTnLst><p:par>"
                + "<p:cTn id=\"2\" presetID=\"10\" spid=\"42\"><p:stCondLst><p:cond delay=\"0\"/></p:stCondLst>"
                + "<p:childTnLst><p:set><p:cBhvr><p:tgtEl><p:spTgt spid=\"42\"/></p:tgtEl></p:cBhvr></p:set>"
                + "</p:childTnLst></p:cTn></p:par></p:childTnLst></p:cTn></p:par></p:tnLst></p:timing></p:sld>"
            slideXML = slideXML.replacingOccurrences(of: "</p:sld>", with: timingXML)
            let doc = try XMLTreeParser.parse(Data(slideXML.utf8), partName: "slide1.xml")
            try pkg.setXMLPart("/ppt/slides/slide1.xml", contentType: OPCContentTypes.slide, document: doc)
        }

        let loaded = try Presentation(package: pkg, limits: .standard)
        let resolvedSlide = loaded.resolvedSlideForRendering(loaded.slides[0], slideIndex: 0)
        #expect(resolvedSlide.background == .solid(.hex("0000FF")))
        #expect(loaded.effectiveTheme(for: loaded.slides[0]).usesDarkMasterBackground)

        let reserialized = try OPCPackage(data: try loaded.data())
        let outSlideXML = String(data: try #require(reserialized.partData("/ppt/slides/slide1.xml")), encoding: .utf8) ?? ""
        #expect(outSlideXML.contains("id=\"42\""))
        #expect(outSlideXML.contains("overrideClrMapping"))
        #expect(outSlideXML.contains("spid=\"42\""))
    }
}
