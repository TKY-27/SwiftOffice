import Foundation
import Testing
import SwiftOfficeCore
@testable import SwiftOfficeRender
@testable import SwiftPPTX

@Suite("Wave 4 Remediation: SwiftOfficeRender (PDF 1.4, SFNT/CFF, EMF/BMP/SVG) & SwiftPPTX (OPC GC, Merger, XSD)")
struct Wave4RemediationTests {

    @Test("F-01 & F-12: Localized CJK font indexing and ThemeFonts East-Asian script overrides")
    func localizedCJKFontIndexingAndThemeScriptOverrides() {
        var fonts = ThemeFonts(
            major: FontSet(latin: "Aptos Display", eastAsian: nil),
            minor: FontSet(latin: "Aptos", eastAsian: nil),
            majorScriptOverrides: ["Jpan": "Hiragino Sans", "Hans": "PingFang SC"],
            minorScriptOverrides: ["Jpan": "Yu Gothic", "Hang": "Apple SD Gothic Neo"]
        )
        #expect(fonts.resolvedEastAsian(major: true, language: "ja-JP") == "Hiragino Sans")
        #expect(fonts.resolvedEastAsian(major: true, language: "zh-CN") == "PingFang SC")
        #expect(fonts.resolvedEastAsian(major: false, language: "ko-KR") == "Apple SD Gothic Neo")
        #expect(fonts.resolveTypefaceToken("+mj-ea", language: "ja-JP") == "Hiragino Sans")
        #expect(fonts.resolveTypefaceToken("+mn-ea", language: "ja-JP") == "Yu Gothic")

        fonts.major.eastAsian = "+mj-ea"
        #expect(fonts.resolvedEastAsian(major: true, language: "ja-JP") == "Hiragino Sans")

        #if os(macOS)
        if FileManager.default.fileExists(atPath: "/System/Library/Fonts/ヒラギノ角ゴシック W3.ttc") {
            let enFace = OfficeFontRegistry.shared.resolveFont(family: "Hiragino Sans", bold: false, italic: false)
            let jaFace = OfficeFontRegistry.shared.resolveFont(family: "ヒラギノ角ゴシック", bold: false, italic: false)
            #expect(enFace != nil)
            #expect(jaFace != nil)
            #expect(enFace?.glyphID(for: 0x660E) != nil)
        }
        #endif
    }

    @Test("F-02, F-13, F-14, F-15: Embedded synthetic fallback TrueType, shared-GID ToUnicode, CFF ROS & gradient bounds")
    func pdfSyntheticFallbackSharedGIDToUnicodeAndGradientBounds() throws {
        let fallbackEntries: [UInt16: PDFFallbackGlyphEntry] = [
            1: PDFFallbackGlyphEntry(utf16Units: Array("明".utf16), width1000: 1_000),
            2: PDFFallbackGlyphEntry(utf16Units: Array("🚀".utf16), width1000: 1_000)
        ]
        let syntheticTTF = PDFSyntheticFallbackFont.buildTrueTypeData(entriesByCode: fallbackEntries)
        #expect(SFNTFontFace.computeOpenTypeChecksum(syntheticTTF) == 0xB1B0_AFBA)
        let parsedSynthetic = SFNTFontFace.parseFaces(from: syntheticTTF)
        #expect(parsedSynthetic.first?.numGlyphs == 3)

        let gradientStops = [
            GradientStop(position: 0.0, color: .hex("112233")),
            GradientStop(position: 0.5, color: .hex("445566")),
            GradientStop(position: 0.5, color: .hex("778899")),
            GradientStop(position: 1.0, color: .hex("AABBCC"))
        ]
        let page = OfficePage(
            size: SlideSize(width: .pt(400), height: .pt(220)),
            elements: [
                .shape(AutoShape(
                    .rectangle,
                    frame: .pt(x: 10, y: 10, width: 380, height: 200),
                    fill: .linearGradient(stops: gradientStops, angleDegrees: 45),
                    text: TextBody("明石市魚住町 🚀 A\u{0020}B\u{00A0}C 葛\u{E0100}")
                ))
            ],
            theme: .japanese
        )

        let forcedFallbackPDF = try PDFFontEmbedder.$disableSystemFontFallback.withValue(true) {
            try PDFDrawing.render([page])
        }
        let fallbackText = String(decoding: forcedFallbackPDF, as: UTF8.self)
        #expect(!fallbackText.contains("HeiseiKakuGo-W5"))
        #expect(fallbackText.contains("/BaseFont /SwiftOfficeFallback"))
        #expect(fallbackText.contains("/FontFile2"))
        #expect(fallbackText.contains("/Bounds [0.5 0.5001]"))

        let normalPDF = try PDFDrawing.render([page])
        let normalText = String(decoding: normalPDF, as: UTF8.self)
        #expect(!normalText.contains("HeiseiKakuGo-W5"))
        #expect(normalText.contains("/ToUnicode"))
    }

    @Test("F-04, F-05, F-16, F-17, F-18: EMF LINETO, 40B BI_BITFIELDS BMP, SVG metafile/IDs, CFF Type 2 & Theme/Pie")
    func emfBmpSvgCffAndThemeColorAndPiePercentRemediation() throws {
        let emfBytes = Self.makeMinimalEMFLineto(toX: 180, toY: 90)
        let emfAsset = ImageAsset(data: emfBytes, formatHint: .emf)
        let decodedEMF = try MetafileDecoder.decode(emfBytes, targetWidthPt: 200, targetHeightPt: 100)
        let hasExpectedLineEndpoint = decodedEMF.contains { cmd in
            guard case .path(let subpaths, _, _, _, _, _) = cmd else { return false }
            return subpaths.flatMap { $0 }.contains { seg in
                if case .lineTo(let x, let y) = seg { return abs(x - 180) < 0.01 && abs(y - 90) < 0.01 }
                return false
            }
        }
        #expect(hasExpectedLineEndpoint)

        let bmpBytes = Self.make40ByteBitfieldsBMP(r: 0xE0, g: 0x40, b: 0x20)
        let decodedBMP = try BMPDecoderEngine.decode(Array(bmpBytes), limits: .standard)
        #expect(decodedBMP.width == 1 && decodedBMP.height == 1)
        #expect(decodedBMP.rgba[0] == 0xE0 && decodedBMP.rgba[1] == 0x40 && decodedBMP.rgba[2] == 0x20)

        let wmfWithText = Self.makeMinimalWMFText("SVG_WMF_TEXT")
        let svgElements: [SlideElement] = [
            .picture(Picture(
                ImageAsset(data: wmfWithText, formatHint: .wmf),
                frame: .pt(x: 10, y: 10, width: 120, height: 60)
            )),
            .picture(Picture(emfAsset, frame: .pt(x: 140, y: 10, width: 120, height: 60))),
            .chart(ChartElement(
                SlideChart(
                    .pie,
                    categories: ["Alpha", "Beta"],
                    series: [ChartSeries(name: "Share", values: [25, 75])],
                    showsDataLabels: false,
                    showsPercentDataLabels: true
                ),
                frame: .pt(x: 10, y: 80, width: 240, height: 110)
            ))
        ]
        let expandedSVG = try VisualElements.expand(svgElements, theme: .office)
        let svg = try SVGDrawing(theme: .office).render(
            expandedSVG,
            size: SlideSize(width: .pt(320), height: .pt(200)),
            idPrefix: "9bad"
        )
        #expect(svg.contains("SVG_WMF_TEXT"))
        #expect(!svg.contains("id=\"9"))
        #expect(svg.contains("25%") && svg.contains("75%"))

        let palette = ThemePalette(
            accent1: .modified(.scheme(.accent2), [.luminanceModulation(50)]),
            accent2: .hex("4080C0")
        )
        let resolvedRGB = try #require(palette.resolve(.accent1))
        #expect(resolvedRGB.0 < 0x40 && resolvedRGB.2 < 0xC0)

        let otf = SyntheticSFNTBuilder.makeOpenTypeCFFFont(familyName: "Wave4CFF", postScriptName: "Wave4CFF-Regular")
        let otfFace = try #require(SFNTFontFace.parseFaces(from: otf).first)
        let subsetCFF = try #require(otfFace.subsetCIDKeyedCFFData(orderedOriginalGIDs: [1, 1, 2]))
        let reparsedSubset = try #require(CFFTable(cffData: subsetCFF))
        #expect(reparsedSubset.isCIDKeyed && reparsedSubset.numGlyphs == 4)
        #expect(reparsedSubset.cidRegistry == "Adobe" && reparsedSubset.cidOrdering == "Identity")
    }

    @Test("F-03, F-06, F-07, F-08, F-09, F-10, F-11: SlideID non-hijacking, Merger masters, OPC GC, Layout sync & Preserved XML")
    func pptxSlideIDsMergerReachabilityGCLayoutSyncAndPreservedSanitization() throws {
        let negPath = CustomPath(width: -50, height: -20, commands: [.moveTo(x: 0, y: 0), .lineTo(x: 10, y: 10)])
        #expect(negPath.width == 0 && negPath.height == 0)
        let parseErr = CustomGeometryXMLParseError.invalidRootElement("bad")
        #expect(parseErr.errorDescription?.isEmpty == false)

        let deck = Presentation(
            sections: [
                Presentation.Section(
                    name: "Main",
                    slideIDs: [SlideID("slide-256"), SlideID("slide-257"), SlideID("slide-258"), SlideID("slide-258")]
                )
            ],
            slides: [
                Slide(id: SlideID("slide-256"), layout: .titleSlide, title: "S1"),
                Slide(id: SlideID("slide-257"), layout: .titleAndContent, title: "S2", notes: "Note 2"),
                Slide(
                    id: SlideID("slide-258"),
                    layout: .blank,
                    comments: [SlideComment(authorName: "Ada", authorInitials: "AL", text: "Check", createdAt: "2026-12-15")]
                )
            ]
        )
        let savedInitial = try deck.data()
        var reopened = try Presentation(data: savedInitial)
        #expect(reopened.slides[2].comments.first?.createdAt == "2026-12-15T00:00:00Z")

        reopened.slides.remove(at: 1)
        reopened.insertSlide(Slide(layout: .comparison, title: "Inserted Comparison"), at: 1)

        let unsafePreserved = PreservedElement(
            xml: XMLElement("p:sp", [("r:id", "rIdDangling")], elements: [
                XMLElement("p:nvSpPr", elements: [
                    XMLElement("p:cNvPr", [("id", "42"), ("name", "Unsafe")], elements: [
                        XMLElement("a:hlinkClick", [("xmlns:r", OPCNamespaces.relationships), ("r:id", "rIdJS")])
                    ]),
                    XMLElement("p:cNvSpPr"),
                    XMLElement("p:nvPr")
                ]),
                XMLElement("p:spPr")
            ]),
            relationships: [
                PreservedRelationship(
                    oldId: "rIdJS", type: OPCRelationshipTypes.hyperlink, target: "javascript:alert(1)", isExternal: true
                )
            ]
        )
        reopened.slides[0].elements.append(.preserved(unsafePreserved))

        let resavedBytes = try reopened.data()
        let resavedPkg = try OPCPackage(data: resavedBytes)
        let presDoc = try #require(try resavedPkg.xmlPart("/ppt/presentation.xml"))
        let emittedSldIDs = presDoc.root.firstChild(localName: "sldIdLst")?.children(localName: "sldId")
            .compactMap { $0[attribute: "id"] } ?? []
        #expect(emittedSldIDs == ["256", "259", "258"])

        let presXMLString = try XMLWriter.serializeToString(presDoc)
        #expect(!presXMLString.contains("id=\"257\""))
        let slide1Str = try XMLWriter.serializeToString(try #require(try resavedPkg.xmlPart("/ppt/slides/slide1.xml")))
        #expect(!slide1Str.contains("rIdDangling") && !slide1Str.contains("javascript:") && !slide1Str.contains("hlinkClick"))

        try Self.verifyChartStyleRetentionAndOrphanGC()
        try Self.verifyNotesAndHandoutMasterMergeAndLayoutSync()
    }
}

extension Wave4RemediationTests {
    static func verifyChartStyleRetentionAndOrphanGC() throws {
        let pngBytes = try PNGCodec.encodeRGBA(width: 2, height: 2, rgba: [UInt8](repeating: 200, count: 16))
        let baseDeck = Presentation {
            Slide(layout: .titleOnly, title: "Keep")
            Slide(layout: .blank) {
                Picture(ImageAsset(data: pngBytes, formatHint: .png), frame: .inches(x: 1, y: 1, width: 2, height: 2))
                SlideChart(
                    .columnClustered,
                    title: "Sales",
                    categories: ["Q1", "Q2"],
                    series: [ChartSeries(name: "S1", values: [10, 20])]
                )
            }
        }
        var pkg = try OPCPackage(data: try baseDeck.data())
        let styleStr = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>"
            + "<cs:chartStyle xmlns:cs=\"http://schemas.microsoft.com/office/drawing/2012/chartStyle\" id=\"102\"/>"
        let styleXML = Data(styleStr.utf8)
        pkg.setBinaryPart(
            "/ppt/charts/style1.xml",
            contentType: "application/vnd.ms-office.chartstyle+xml",
            data: styleXML
        )
        pkg.addRelationship(
            from: "/ppt/charts/chart1.xml",
            type: "http://schemas.microsoft.com/office/2011/relationships/chartStyle",
            target: "style1.xml"
        )
        let enrichedBytes = try pkg.serialize()

        var loaded = try Presentation(data: enrichedBytes)
        let keptPkg = try OPCPackage(data: try loaded.data())
        #expect(keptPkg.hasPart("/ppt/charts/style1.xml"))
        #expect(keptPkg.relationships(for: "/ppt/charts/chart1.xml").contains { $0.target == "style1.xml" })

        loaded.removeSlide(withID: loaded.slides[1].id)
        let prunedPkg = try OPCPackage(data: try loaded.data())
        #expect(!prunedPkg.hasPart("/ppt/charts/style1.xml"))
        #expect(!prunedPkg.hasPart("/ppt/charts/chart1.xml"))
        #expect(!prunedPkg.partPaths.contains { $0.hasPrefix("/ppt/media/") })
        #expect(!prunedPkg.partPaths.contains { $0.hasPrefix("/ppt/embeddings/") })
    }

    static func verifyNotesAndHandoutMasterMergeAndLayoutSync() throws {
        var sourcePkg = try OPCPackage(data: try Presentation(slides: [
            Slide(layout: .titleSlide, title: "Source", notes: "Notes")
        ]).data())
        for num in 2...11 {
            sourcePkg.removePart("/ppt/slideLayouts/slideLayout\(num).xml")
        }
        let handoutStr = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>"
            + "<p:handoutMaster xmlns:a=\"http://schemas.openxmlformats.org/drawingml/2006/main\" "
            + "xmlns:r=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships\" "
            + "xmlns:p=\"http://schemas.openxmlformats.org/presentationml/2006/main\">"
            + "<p:cSld><p:spTree><p:nvGrpSpPr><p:cNvPr id=\"1\" name=\"\"/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr>"
            + "<p:grpSpPr/></p:spTree></p:cSld>"
            + "<p:clrMap bg1=\"lt1\" tx1=\"dk1\" bg2=\"lt2\" tx2=\"dk2\" accent1=\"accent1\" accent2=\"accent2\" "
            + "accent3=\"accent3\" accent4=\"accent4\" accent5=\"accent5\" accent6=\"accent6\" "
            + "hlink=\"hlink\" folHlink=\"folHlink\"/></p:handoutMaster>"
        sourcePkg.setBinaryPart(
            "/ppt/handoutMasters/handoutMaster1.xml",
            contentType: "application/vnd.openxmlformats-officedocument.presentationml.handoutMaster+xml",
            data: Data(handoutStr.utf8)
        )
        sourcePkg.addRelationship(
            from: "/ppt/handoutMasters/handoutMaster1.xml",
            type: OPCRelationshipTypes.theme,
            target: "../theme/theme1.xml"
        )
        let hmRel = sourcePkg.addRelationship(
            from: "/ppt/presentation.xml",
            type: "http://schemas.openxmlformats.org/officeDocument/2006/relationships/handoutMaster",
            target: "handoutMasters/handoutMaster1.xml"
        )
        if var presDoc = try sourcePkg.xmlPart("/ppt/presentation.xml") {
            let hmNode = XMLElement("p:handoutMasterIdLst", elements: [
                XMLElement("p:handoutMasterId", [("r:id", hmRel)])
            ])
            presDoc.root.children.insert(.element(hmNode), at: 1)
            try sourcePkg.setXMLPart(
                "/ppt/presentation.xml", contentType: OPCContentTypes.presentation, document: presDoc
            )
        }

        var singleLayoutDeck = try Presentation(data: try sourcePkg.serialize())
        singleLayoutDeck.addSlide(Slide(layout: .twoContent, title: "Needs TwoObj Layout"))
        let syncedPkg = try OPCPackage(data: try singleLayoutDeck.data())
        let masterDoc = try #require(try syncedPkg.xmlPart("/ppt/slideMasters/slideMaster1.xml"))
        let masterLayoutRelIDs = Set(
            masterDoc.root.firstChild(localName: "sldLayoutIdLst")?.children(localName: "sldLayoutId")
                .compactMap { $0[attribute: "r:id"] } ?? []
        )
        let slide2LayoutRel = try #require(syncedPkg.relationships(for: "/ppt/slides/slide2.xml").first {
            $0.type == OPCRelationshipTypes.slideLayout
        })
        let slide2LayoutPath = OPCPackage.resolveTarget(slide2LayoutRel.target, relativeTo: "/ppt/slides/slide2.xml")
        let masterPath = "/ppt/slideMasters/slideMaster1.xml"
        let masterRelToSlide2Layout = try #require(syncedPkg.relationships(for: masterPath).first {
            !$0.isExternal && OPCPackage.resolveTarget($0.target, relativeTo: masterPath) == slide2LayoutPath
        })
        #expect(masterLayoutRelIDs.contains(masterRelToSlide2Layout.id))

        var emptyTarget = Presentation(slides: [Slide(layout: .blank)])
        emptyTarget.append(contentsOf: singleLayoutDeck)
        let mergedPkg = try OPCPackage(data: try emptyTarget.data())
        let mergedPres = try #require(try mergedPkg.xmlPart("/ppt/presentation.xml"))
        #expect(mergedPres.root.firstChild(localName: "notesMasterIdLst") != nil)
        #expect(mergedPres.root.firstChild(localName: "handoutMasterIdLst") != nil)
    }

    static func makeMinimalEMFLineto(toX: Int32, toY: Int32) -> Data {
        var out = Data()
        func put32(_ v: UInt32) {
            out.append(contentsOf: [
                UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 24) & 0xFF)
            ])
        }
        put32(1); put32(88)
        put32(0); put32(0); put32(200); put32(100)
        put32(0); put32(0); put32(7_000); put32(3_500)
        put32(0x464D_4520); put32(0x0001_0000)
        put32(140); put32(4); put32(1)
        put32(0); put32(0); put32(0)
        put32(200); put32(100); put32(70); put32(35)
        put32(27); put32(16); put32(10); put32(20)
        put32(54); put32(16); put32(UInt32(bitPattern: toX)); put32(UInt32(bitPattern: toY))
        put32(14); put32(20); put32(0); put32(0); put32(20)
        return out
    }

    static func make40ByteBitfieldsBMP(r: UInt8, g: UInt8, b: UInt8) -> Data {
        var d = Data()
        func put16(_ v: UInt16) { d.append(contentsOf: [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF)]) }
        func put32(_ v: UInt32) {
            d.append(contentsOf: [
                UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 24) & 0xFF)
            ])
        }
        d.append(contentsOf: [0x42, 0x4D])
        put32(70); put16(0); put16(0); put32(66)
        put32(40); put32(1); put32(1); put16(1); put16(32)
        put32(3); put32(4); put32(2_835); put32(2_835); put32(0); put32(0)
        put32(0x00FF_0000); put32(0x0000_FF00); put32(0x0000_00FF)
        d.append(contentsOf: [b, g, r, 0xFF])
        return d
    }

    static func makeMinimalWMFText(_ text: String) -> Data {
        let ascii = Array(text.utf8)
        let strWords = (ascii.count + 1) / 2
        let textRecWords = UInt32(3 + 3 + strWords)
        var d = Data()
        func put16(_ v: UInt16) { d.append(contentsOf: [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF)]) }
        func put32(_ v: UInt32) {
            d.append(contentsOf: [
                UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 24) & 0xFF)
            ])
        }
        put16(1); put16(9); put16(0x0300); put32(9 + 5 + 5 + textRecWords + 3)
        put16(0); put32(textRecWords); put16(0)
        put32(5); put16(0x020B); put16(0); put16(0)
        put32(5); put16(0x020C); put16(100); put16(200)
        put32(textRecWords); put16(0x0521); put16(UInt16(ascii.count))
        for b in ascii { d.append(b) }
        if ascii.count % 2 != 0 { d.append(0) }
        put16(30); put16(20)
        put32(3); put16(0x0000)
        return d
    }
}

@Test func wave6BPptxThemeScaleKiller() throws {
    var deck = Presentation(slideSize: .standard4x3)
    var slide = Slide(layout: .titleAndContent)
    slide.elements.append(
        .textBox(TextBox("4:3 Master Geometry", frame: .inches(x: 1, y: 1, width: 6, height: 2)))
    )
    deck.slides.append(slide)
    let bytes = try deck.data()
    let archive = try ZIPArchive(data: bytes)
    let masterXML = try #require(archive["ppt/slideMasters/slideMaster1.xml"])
    let xmlText = String(decoding: masterXML, as: UTF8.self)
    var extValues: [Int64] = []
    for chunk in xmlText.components(separatedBy: "cx=\"")[1...] {
        if let quoteIdx = chunk.firstIndex(of: "\""), let val = Int64(chunk[..<quoteIdx]) {
            extValues.append(val)
        }
    }
    #expect(!extValues.isEmpty)
    for cxVal in extValues {
        #expect(cxVal <= deck.slideSize.width.emu)
    }
}
