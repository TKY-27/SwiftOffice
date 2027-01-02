import Foundation
import Testing
import SwiftOfficeCore
@testable import SwiftOfficeRender
@testable import SwiftPPTX

@Suite("Picture codecs, fonts, geometry and slide typography")
struct CodecAndTypographyTests {

    @Test("Shapes far larger than the page are cut off when a page becomes a picture", arguments: [1, 1_000_000, 12_700_000_000])
    func hugeShapes(childLength: Int64) throws {
        // A group enlarges its content, here to as much as 10^22 points.
        let content = OfficeFrame(x: .zero, y: .zero, width: .emu(childLength), height: .emu(childLength))
        let shape = AutoShape(frame: .pt(x: -500, y: -500, width: 1_000, height: 1_000), fill: .hex("FF0000"))
        let group = ShapeGroup(
            frame: OfficeFrame(x: .zero, y: .zero, width: .emu(.max), height: .emu(.max)), childCoordinateFrame: content,
            elements: [.shape(shape)]
        )
        let page = OfficePage(size: .pt(width: 60, height: 60), elements: [.group(group)], theme: .office)
        #expect(try page.softwareRasterize(scale: 1).toRGBABytes().count == 60 * 60 * 4)
        #expect(throws: Never.self) { try page.export(.png()) }
    }

    @Test("JPEGCodec.encodeRGBA and decodeToRGBA preserve pure green, red, and blue within < 8 levels")
    func jpegEncodeDecodeRGBPrimaryChromaFidelity() throws {
        let primaries: [(label: String, r: UInt8, g: UInt8, b: UInt8)] = [
            ("green", 0, 255, 0),
            ("red", 255, 0, 0),
            ("blue", 0, 0, 255)
        ]
        for primary in primaries {
            var pixelBlock: [UInt8] = []
            pixelBlock.reserveCapacity(8 * 8 * 4)
            for _ in 0..<64 {
                pixelBlock.append(contentsOf: [primary.r, primary.g, primary.b, 255])
            }
            let encoded = try JPEGCodec.encodeRGBA(width: 8, height: 8, rgba: pixelBlock, quality: 0.98)
            let decoded = try JPEGCodec.decodeToRGBA(encoded)
            #expect(decoded.width == 8 && decoded.height == 8)

            for px in 0..<64 {
                let dr = abs(Int(decoded.rgba[px * 4]) - Int(primary.r))
                let dg = abs(Int(decoded.rgba[px * 4 + 1]) - Int(primary.g))
                let db = abs(Int(decoded.rgba[px * 4 + 2]) - Int(primary.b))
                #expect(dr < 8, "Channel R drift \(dr) >= 8 for \(primary.label)")
                #expect(dg < 8, "Channel G drift \(dg) >= 8 for \(primary.label)")
                #expect(db < 8, "Channel B drift \(db) >= 8 for \(primary.label)")
            }
        }
    }

    @Test("SFNTFontFace computes valid OpenType checksums from TTC slices and synthesizes CID-keyed CFF streams")
    func ttcZeroCopyStandaloneChecksumAndCIDKeyedCFFSynthesis() throws {
        let ttf = SyntheticSFNTBuilder.makeTrueTypeFont(
            familyName: "TestTTCTest",
            postScriptName: "TestTTCTest-Regular"
        )
        var shiftedTTF = ttf
        let dirTableCount = Int(SFNTFontFace.u16BE(shiftedTTF, 4))
        for idx in 0..<dirTableCount {
            let offPos = 12 + idx * 16 + 8
            let shifted = SFNTFontFace.u32BE(shiftedTTF, offPos) + 16
            shiftedTTF[offPos] = UInt8((shifted >> 24) & 0xFF)
            shiftedTTF[offPos + 1] = UInt8((shifted >> 16) & 0xFF)
            shiftedTTF[offPos + 2] = UInt8((shifted >> 8) & 0xFF)
            shiftedTTF[offPos + 3] = UInt8(shifted & 0xFF)
        }
        var ttc = Data([
            0x74, 0x74, 0x63, 0x66, 0x00, 0x01, 0x00, 0x00,
            0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x10
        ])
        ttc.append(shiftedTTF)

        let ttcFaces = SFNTFontFace.parseFaces(from: ttc, familyAlias: "TestTTCTest")
        let face = try #require(ttcFaces.first)
        let standalone = try #require(face.standaloneTrueTypeData())
        #expect(SFNTFontFace.computeOpenTypeChecksum(standalone) == 0xB1B0_AFBA)

        let numTables = Int(SFNTFontFace.u16BE(standalone, 4))
        #expect(numTables == 8)
        for idx in 0..<numTables {
            let recOff = 12 + idx * 16
            let tag = SFNTFontFace.u32BE(standalone, recOff)
            let recordedSum = SFNTFontFace.u32BE(standalone, recOff + 4)
            let tOff = Int(SFNTFontFace.u32BE(standalone, recOff + 8))
            let tLen = Int(SFNTFontFace.u32BE(standalone, recOff + 12))
            let paddedLen = tLen + ((4 - (tLen % 4)) % 4)
            var slice = Data(standalone[tOff..<(tOff + paddedLen)])
            if tag == 0x6865_6164 {
                slice[slice.startIndex + 8] = 0
                slice[slice.startIndex + 9] = 0
                slice[slice.startIndex + 10] = 0
                slice[slice.startIndex + 11] = 0
            }
            #expect(SFNTFontFace.computeOpenTypeChecksum(slice) == recordedSum)
        }

        let otf = SyntheticSFNTBuilder.makeOpenTypeCFFFont(
            familyName: "TestCIDOTF",
            postScriptName: "TestCIDOTF-Regular"
        )
        let otfFace = try #require(SFNTFontFace.parseFaces(from: otf).first)
        let cidStream = try #require(otfFace.cidKeyedCFFData())
        let reparsedCFF = try #require(
            CFFTable(containerData: cidStream, tableOffset: 0, tableLength: cidStream.count)
        )
        #expect(reparsedCFF.isCIDKeyed)
        #expect(reparsedCFF.numGlyphs == 4)

        let core14Page = OfficePage(
            size: OfficeSize(width: .pt(240), height: .pt(100)),
            elements: [
                .textBox(TextBox(
                    TextBody("Wi", style: TextStyle(fontSize: 20, fonts: FontSet(latin: "Helvetica"))),
                    frame: .pt(x: 20, y: 20, width: 180, height: 50)
                ))
            ]
        )
        let pdfBytes = try PDFDrawing.render([core14Page])
        let pdfStr = String(pdfBytes.map { Character(UnicodeScalar($0)) })
        #expect(pdfStr.contains("/BaseFont /Helvetica"))
        #expect(abs(PDFFontEmbedder.standard14AdvanceFactor(for: "W", baseFont: "Helvetica") - 0.944) < 1e-6)
        #expect(abs(PDFFontEmbedder.standard14AdvanceFactor(for: "i", baseFont: "Helvetica") - 0.222) < 1e-6)
    }

    @Test("CustomGeometry normalizes EMU refs, splits mixed scripts, rotates eaVert, and decodes Shift-JIS WMF")
    func customGeometryEMUPathMixMixedScriptSubRunsEaVertAndMetafileShiftJISRotatedText() throws {
        let mixedCustXML = """
        <a:custGeom xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main">
          <a:avLst/>
          <a:gdLst><a:gd name="halfW" fmla="*/ w 1 2"/></a:gdLst>
          <a:ahLst/><a:cxnLst/>
          <a:rect l="0" t="0" r="r" b="b"/>
          <a:pathLst>
            <a:path w="100" h="50">
              <a:moveTo><a:pt x="0" y="0"/></a:moveTo>
              <a:lnTo><a:pt x="50" y="25"/></a:lnTo>
              <a:lnTo><a:pt x="halfW" y="h"/></a:lnTo>
              <a:lnTo><a:pt x="w" y="50"/></a:lnTo>
              <a:close/>
            </a:path>
          </a:pathLst>
        </a:custGeom>
        """
        let geomDoc = try XMLTreeParser.parse(Data(mixedCustXML.utf8), partName: "mixed.xml")
        let geom = try CustomGeometry(xmlElement: geomDoc.root)
        let resolved = geom.resolve(width: 200, height: 100)
        #expect(resolved.count == 1)
        for op in resolved[0].operations {
            switch op {
            case .moveTo(let pt), .lineTo(let pt):
                #expect(pt.x >= -0.01 && pt.x <= 200.01 && pt.y >= -0.01 && pt.y <= 100.01)
            default:
                break
            }
        }

        let latinData = SyntheticSFNTBuilder.makeTrueTypeFont(
            familyName: "TestLatinOnly", postScriptName: "TestLatinOnly-Regular"
        )
        let cjkData = SyntheticSFNTBuilder.makeOpenTypeCFFFont(
            familyName: "TestCJKOnly", postScriptName: "TestCJKOnly-Regular"
        )
        #expect(OfficeFontRegistry.registerFontData(latinData, familyAlias: "TestLatinOnly"))
        #expect(OfficeFontRegistry.registerFontData(cjkData, familyAlias: "TestCJKOnly"))

        let mixedStyle = TextStyle(
            fontSize: 18,
            color: .rgb(10, 20, 30),
            fonts: FontSet(latin: "TestLatinOnly", eastAsian: "TestCJKOnly")
        )
        let eaBody = TextBody("Aー「語」", style: mixedStyle, direction: .eastAsianVertical)
        let page = OfficePage(
            size: OfficeSize(width: .pt(200), height: .pt(200)),
            elements: [
                .textBox(TextBox(TextBody("A漢 語", style: mixedStyle), frame: .pt(x: 10, y: 10, width: 180, height: 50))),
                .textBox(TextBox(eaBody, frame: .pt(x: 10, y: 70, width: 80, height: 120)))
            ]
        )
        var canvas = try SoftwareCanvas(
            width: 200, height: 200, background: CanvasRGBA(r: 255, g: 255, b: 255, a: 255)
        )
        SoftwarePagePainter(theme: .office).paint(page.elements, into: &canvas)
        #expect(canvas.buffer.contains { $0 < 250 })
        let mixedPDF = try PDFDrawing.render([page])
        let mixedPDFStr = String(mixedPDF.map { Character(UnicodeScalar($0)) })
        #expect(mixedPDFStr.contains("TestLatinOnly-Regular"))
        #expect(mixedPDFStr.contains("TestCJKOnly-Regular"))

        let wmf = Self.makeShiftJISRotatedWMF()
        let cmds = try MetafileDecoder.decode(wmf, targetWidthPt: 100, targetHeightPt: 100)
        let textCmd = try #require(cmds.compactMap { cmd -> (String, Double, Double, Double)? in
            if case let .text(str, x, y, _, _, _, _, _, rot) = cmd { return (str, x, y, rot) }
            return nil
        }.first)
        #expect(textCmd.0 == "日本語")
        #expect(abs(textCmd.3 - 90.0) < 0.01)
        #expect(abs(textCmd.1 - 50.0) < 15.0)
    }

    @Test("Presentation round-trips mutated theme/language, extended props, ID dedup, preserved replaceText, and merge")
    func roundTripThemeDefaultLanguageExtendedPropsSlideIDDedupPreservedReplaceAndMerge() throws {
        var base = Presentation(
            theme: .office,
            defaultLanguage: "en-US",
            properties: DocumentProperties(
                title: "Deck A",
                manager: "Grace Hopper",
                application: "DeckForge",
                appVersion: "16.0500",
                totalEditingMinutes: 37
            ),
            slides: [
                Slide(id: SlideID("dup-id"), title: "Intro"),
                Slide(id: SlideID("target-s2"), title: "Target")
            ]
        )
        base.append(Slide(id: SlideID("dup-id"), title: "Deduplicated"))
        #expect(Set(base.slides.map(\.id)).count == 3)

        let bytes1 = try base.data(options: PresentationWriteOptions(validatesBeforeWriting: true, generatorName: "DeckForge"))
        var reopened = try Presentation(data: bytes1)
        #expect(reopened.properties.totalEditingMinutes == 37)
        #expect(reopened.properties.manager == "Grace Hopper")
        #expect(reopened.properties.application == "DeckForge")
        #expect(reopened.properties.appVersion == "16.0500")

        reopened.theme = .midnight
        reopened.defaultLanguage = "ja-JP"
        let bytes2 = try reopened.data(options: PresentationWriteOptions(validatesBeforeWriting: true))
        let pkg2 = try OPCPackage(data: bytes2)
        let masterStr = String(
            decoding: try #require(pkg2.partData("/ppt/slideMasters/slideMaster1.xml")),
            as: UTF8.self
        )
        #expect(masterStr.contains("bg1=\"dk1\""))
        let presStr = String(
            decoding: try #require(pkg2.partData("/ppt/presentation.xml")),
            as: UTF8.self
        )
        #expect(presStr.contains("lang=\"ja-JP\""))

        let reopened2 = try Presentation(data: bytes2)
        #expect(reopened2.theme.palette.accent1 == Theme.midnight.palette.accent1)
        #expect(reopened2.defaultLanguage == "ja-JP")

        let incomingData = try Self.makeDeckWithPreservedLinkAndEmbeddedFont()
        var deckB = try Presentation(data: incomingData)
        #expect(deckB.plainText().contains("Jump to {{DEST}}"))
        let replacedCount = deckB.replaceText("{{DEST}}", with: " SlideB2 ")
        #expect(replacedCount == 1)
        #expect(deckB.plainText().contains("Jump to  SlideB2"))

        var merged = reopened2
        merged.appendSlides(of: deckB)
        let mergedBytes = try merged.data(options: PresentationWriteOptions(validatesBeforeWriting: true))
        let mergedPkg = try OPCPackage(data: mergedBytes)

        let slide4Rels = mergedPkg.relationships(for: "/ppt/slides/slide4.xml")
        #expect(slide4Rels.contains { $0.target == "slide5.xml" })

        let mergedPresXML = String(
            decoding: try #require(mergedPkg.partData("/ppt/presentation.xml")),
            as: UTF8.self
        )
        #expect(mergedPresXML.contains("embeddedFontLst"))
        #expect(mergedPresXML.contains("CustomEmbedSans"))
        let mergedPresRels = mergedPkg.relationships(for: "/ppt/presentation.xml")
        #expect(mergedPresRels.contains { $0.type.hasSuffix("/font") })
    }
}

// MARK: - Binary & Package Test Fixtures

extension CodecAndTypographyTests {
    private static func makeShiftJISRotatedWMF() -> Data {
        var recs: [UInt8] = []
        func u16(_ v: UInt16, into out: inout [UInt8]) {
            out.append(UInt8(v & 0xFF))
            out.append(UInt8((v >> 8) & 0xFF))
        }
        func i16(_ v: Int16, into out: inout [UInt8]) {
            u16(UInt16(bitPattern: v), into: &out)
        }
        func u32(_ v: UInt32, into out: inout [UInt8]) {
            out.append(UInt8(v & 0xFF))
            out.append(UInt8((v >> 8) & 0xFF))
            out.append(UInt8((v >> 16) & 0xFF))
            out.append(UInt8((v >> 24) & 0xFF))
        }
        func appendRecord(funcCode: UInt16, payload: [UInt8]) {
            let wordLen = UInt32(3 + payload.count / 2)
            u32(wordLen, into: &recs)
            u16(funcCode, into: &recs)
            recs.append(contentsOf: payload)
        }

        var winExt: [UInt8] = []
        i16(100, into: &winExt)
        i16(100, into: &winExt)
        appendRecord(funcCode: 0x020C, payload: winExt)

        var fontPayload: [UInt8] = []
        i16(-16, into: &fontPayload)
        i16(0, into: &fontPayload)
        i16(-900, into: &fontPayload)
        i16(-900, into: &fontPayload)
        i16(400, into: &fontPayload)
        fontPayload.append(contentsOf: [0, 0, 0, 128, 0, 0, 0, 0])
        var faceBytes = Array("MS Gothic".utf8)
        while faceBytes.count < 14 { faceBytes.append(0) }
        fontPayload.append(contentsOf: faceBytes)
        appendRecord(funcCode: 0x02FB, payload: fontPayload)

        var selObj: [UInt8] = []
        u16(0, into: &selObj)
        appendRecord(funcCode: 0x012D, payload: selObj)

        var alignPayload: [UInt8] = []
        u16(2, into: &alignPayload)
        appendRecord(funcCode: 0x012E, payload: alignPayload)

        var textPayload: [UInt8] = []
        i16(6, into: &textPayload)
        textPayload.append(contentsOf: [0x93, 0xFA, 0x96, 0x7B, 0x8C, 0xEA])
        i16(50, into: &textPayload)
        i16(50, into: &textPayload)
        appendRecord(funcCode: 0x0521, payload: textPayload)

        appendRecord(funcCode: 0x0000, payload: [])

        let totalWords = UInt32(9 + recs.count / 2)
        var header: [UInt8] = []
        u16(1, into: &header)
        u16(9, into: &header)
        u16(0x0300, into: &header)
        u32(totalWords, into: &header)
        u16(2, into: &header)
        u32(19, into: &header)
        u16(0, into: &header)
        header.append(contentsOf: recs)
        return Data(header)
    }

    private static func makeDeckWithPreservedLinkAndEmbeddedFont() throws -> Data {
        let seed = Presentation(slides: [Slide(title: "B1"), Slide(title: "B2")])
        var pkg = try OPCPackage(data: seed.data())

        pkg.setBinaryPart(
            "/ppt/fonts/font1.fntdata",
            defaultExtensionType: (ext: "fntdata", mime: "application/x-fontdata"),
            data: Data([0x01, 0x02, 0x03, 0x04])
        )
        let fontRelId = pkg.addRelationship(
            from: "/ppt/presentation.xml",
            type: "http://schemas.openxmlformats.org/officeDocument/2006/relationships/font",
            target: "fonts/font1.fntdata"
        )
        if let presData = try pkg.partData("/ppt/presentation.xml", limits: .standard),
           var presDoc = try? XMLTreeParser.parse(presData, partName: "presentation.xml") {
            let embeddedFontLst = SwiftOfficeCore.XMLElement(
                "p:embeddedFontLst",
                elements: [
                    SwiftOfficeCore.XMLElement("p:embeddedFont", elements: [
                        SwiftOfficeCore.XMLElement("p:font", [("typeface", "CustomEmbedSans")]),
                        SwiftOfficeCore.XMLElement("p:regular", [("r:id", fontRelId)])
                    ])
                ]
            )
            if let defIdx = presDoc.root.children.firstIndex(where: {
                if case .element(let el) = $0 { return el.localName == "defaultTextStyle" }
                return false
            }) {
                presDoc.root.children.insert(.element(embeddedFontLst), at: defIdx)
            } else {
                presDoc.root.children.append(.element(embeddedFontLst))
            }
            try pkg.setXMLPart("/ppt/presentation.xml", contentType: OPCContentTypes.presentation, document: presDoc)
        }

        let linkRelId = pkg.addRelationship(
            from: "/ppt/slides/slide1.xml",
            type: OPCRelationshipTypes.slide,
            target: "slide2.xml"
        )
        if let s1Data = try pkg.partData("/ppt/slides/slide1.xml", limits: .standard),
           var s1Doc = try? XMLTreeParser.parse(s1Data, partName: "slide1.xml"),
           let cSldIdx = s1Doc.root.children.firstIndex(where: {
               if case .element(let el) = $0 { return el.localName == "cSld" }
               return false
           }),
           case .element(var cSld) = s1Doc.root.children[cSldIdx],
           let spTreeIdx = cSld.children.firstIndex(where: {
               if case .element(let el) = $0 { return el.localName == "spTree" }
               return false
           }),
           case .element(var spTree) = cSld.children[spTreeIdx] {
            let customWidget = SwiftOfficeCore.XMLElement(
                "p:customWidget",
                elements: [
                    SwiftOfficeCore.XMLElement("p:nvSpPr", elements: [
                        SwiftOfficeCore.XMLElement("p:cNvPr", [("id", "99"), ("name", "PreservedJump")], elements: [
                            SwiftOfficeCore.XMLElement(
                                "a:hlinkClick",
                                [("r:id", linkRelId), ("action", "ppaction://hlinksldjump")]
                            )
                        ])
                    ]),
                    SwiftOfficeCore.XMLElement("p:txBody", elements: [
                        SwiftOfficeCore.XMLElement("a:p", elements: [
                            SwiftOfficeCore.XMLElement("a:r", elements: [
                                SwiftOfficeCore.XMLElement("a:t", [("xml:space", "preserve")], text: "Jump to {{")
                            ]),
                            SwiftOfficeCore.XMLElement("a:r", elements: [
                                SwiftOfficeCore.XMLElement("a:t", text: "DEST}}")
                            ])
                        ])
                    ])
                ]
            )
            spTree.children.append(.element(customWidget))
            cSld.children[spTreeIdx] = .element(spTree)
            s1Doc.root.children[cSldIdx] = .element(cSld)
            try pkg.setXMLPart("/ppt/slides/slide1.xml", contentType: OPCContentTypes.slide, document: s1Doc)
        }

        return try pkg.serialize()
    }
}
