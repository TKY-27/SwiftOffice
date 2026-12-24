import Foundation
import Testing
@testable import SwiftPPTX

@Suite("Typography, CJK Measurement, Image Headers, and Media Deduplication")
struct TypographyAndMediaTests {

    private static func makeSamplePNG(width: UInt32 = 200, height: UInt32 = 100) -> Data {
        var data = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        func appendUInt32(_ v: UInt32, to buf: inout Data) {
            var be = v.bigEndian
            withUnsafeBytes(of: &be) { buf.append(contentsOf: $0) }
        }
        func appendChunk(_ type: String, payload: Data) {
            appendUInt32(UInt32(payload.count), to: &data)
            let typeBytes = Data(type.utf8)
            data.append(typeBytes)
            data.append(payload)
            appendUInt32(0, to: &data)
        }
        var ihdr = Data()
        appendUInt32(width, to: &ihdr)
        appendUInt32(height, to: &ihdr)
        ihdr.append(contentsOf: [8, 2, 0, 0, 0])
        appendChunk("IHDR", payload: ihdr)
        appendChunk("IEND", payload: Data())
        return data
    }

    @Test("Pure-Swift SHA-256 matches NIST FIPS 180-4 test vectors")
    func sha256StandardVectors() {
        let empty = ImageAsset(data: Data())
        #expect(empty.sha256Hex == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")

        let abc = ImageAsset(data: Data("abc".utf8))
        #expect(abc.sha256Hex == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }

    @Test("PNG header inspection and .fit / .fill placement math avoid frame overflow")
    func imageHeaderAndPlacementMath() throws {
        let png = ImageAsset(data: Self.makeSamplePNG(width: 400, height: 200))
        let meta = try png.inspectMetadata()
        #expect(meta.format == .png)
        #expect(meta.pixelWidth == 400)
        #expect(meta.pixelHeight == 200)

        let target = OfficeFrame.inches(x: 1, y: 1, width: 4, height: 4)

        let fitted = ImageAsset.computePlacement(
            imageSize: (400, 200),
            dpi: (96, 96),
            targetFrame: target,
            placement: .fit,
            manualCrop: .none
        )
        #expect(abs(fitted.frame.width.inches - 4.0) < 0.001)
        #expect(abs(fitted.frame.height.inches - 2.0) < 0.001)
        #expect(abs(fitted.frame.y.inches - 2.0) < 0.001)

        let filled = ImageAsset.computePlacement(
            imageSize: (400, 200),
            dpi: (96, 96),
            targetFrame: target,
            placement: .fill,
            manualCrop: .none
        )
        #expect(filled.frame == target)
        #expect(abs(filled.crop.leadingPercent - 25.0) < 0.5)
        #expect(abs(filled.crop.trailingPercent - 25.0) < 0.5)
        #expect(filled.crop.topPercent == 0)
        #expect(filled.crop.bottomPercent == 0)
    }

    @Test("Identical image referenced across 10 slides deduplicates to a single OPC media part")
    func mediaDeduplicationAcrossSlides() throws {
        let png = ImageAsset(data: Self.makeSamplePNG(width: 120, height: 80))
        let slides = (1...10).map { i in
            Slide(layout: .titleOnly, title: "Slide \(i)") {
                Picture(png, frame: .inches(x: 2, y: 2, width: 4, height: 3), altText: "Logo \(i)")
            }
        }
        let deck = Presentation(slides: slides)
        var options = PresentationWriteOptions()
        options.normalizesPictures = false
        let bytes = try deck.data(options: options)
        let pkg = try OPCPackage(data: bytes)

        let mediaParts = pkg.parts.keys.filter { $0.hasPrefix("/ppt/media/") }
        #expect(mediaParts.count == 1)
    }

    @Test("CJK vertical text, kumimoji, Kinsoku measurement, and ECMA-376 theme vs run font hygiene")
    func japaneseTypographyAndFontRules() throws {
        let jaStyle = TextStyle(
            fontSize: 18,
            fonts: .japanese(latin: "Helvetica Neue", eastAsian: "Hiragino Sans"),
            language: "ja-JP",
            isKumimoji: true
        )
        let body = TextBody(
            "吾輩は猫である。名前はまだ無い。どこで生れたかとんと見当がつかぬ。",
            style: jaStyle,
            autofit: .shrinkText(fontScalePercent: 90),
            direction: .eastAsianVertical
        )

        let heuristic = HeuristicTextMeasurer()
        let metrics = heuristic.measure(body, availableWidth: .inches(3.0), defaultFontSize: 18)
        #expect(metrics.lineCount >= 1)
        #expect(metrics.requiredHeight > .zero)

        let deck = Presentation(theme: .japanese, defaultLanguage: "ja-JP") {
            Slide(layout: .titleAndVerticalText, title: "縦書きと禁則処理の検証") {
                TextBox(body, frame: .inches(x: 7.5, y: 1.8, width: 4.5, height: 4.8))
            }
        }

        let bytes = try deck.data()
        let pkg = try OPCPackage(data: bytes)

        let themeDoc = try #require(try pkg.xmlPart("/ppt/theme/theme1.xml"))
        let fontScheme = try #require(themeDoc.root.firstChild(named: "a:themeElements")?.firstChild(named: "a:fontScheme"))
        for slotName in ["a:majorFont", "a:minorFont"] {
            let slot = try #require(fontScheme.firstChild(named: slotName))
            let names = Array(slot.elementChildren.prefix(3).map(\.name))
            #expect(names == ["a:latin", "a:ea", "a:cs"])
        }

        let slideDoc = try #require(try pkg.xmlPart("/ppt/slides/slide1.xml"))
        let slideXML = try XMLWriter.serializeToString(slideDoc)
        #expect(slideXML.contains("vert=\"eaVert\""))
        #expect(slideXML.contains("kumimoji=\"1\""))
        #expect(!slideXML.contains("typeface=\"\""))
    }
}
