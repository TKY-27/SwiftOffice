import Foundation
import Testing
import SwiftOfficeCore
@testable import SwiftOfficeRender
@testable import SwiftPPTX

@Suite("SFNT/CFF Font Engine, PDF CIDFontType0C Embedder & Pure-Swift Software Renderer")
struct FontEngineAndSoftwareRendererTests {

    /// Name IDs 1 and 2 put a face among four styles, 16 and 17 among all weights.
    @Test func boldIsTheBoldFaceOfTheFamilyAndNotABlackOne() {
        let family = "SwiftOfficeWeights-\(UUID().uuidString.prefix(8))"
        func register(_ style: String, family own: String? = nil, alias: String? = nil) {
            let data = SyntheticSFNTBuilder.makeTrueTypeFont(
                familyName: own ?? family, postScriptName: "\(family)-\(style)", moreNames: [(2, style), (16, family), (17, style)]
            )
            #expect(OfficeFontRegistry.registerFontData(data, familyAlias: alias))
        }
        func resolved(_ name: String, bold: Bool) -> String? {
            OfficeFontRegistry.shared.resolveCustomFont(family: name, bold: bold, italic: false)?.subfamilyName
        }
        register("Regular")
        register("Bold", alias: "\(family) Mine")
        #expect(resolved(family, bold: true) == "Bold", "a name of its own does not take a face out of its family")
        #expect(resolved(family, bold: false) == "Regular")
        register("Black", family: "\(family) Black")
        #expect(resolved(family, bold: true) == "Bold")
        #expect(resolved("\(family) Black", bold: false) == "Black")
    }

    #if !os(WASI) // Fonts are only registered there, not looked for in folders.
    /// Pages of a document look the same whatever was opened before, or is at the same time.
    @Test func aFontDoesNotDependOnEarlierSearches() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("fonts-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        // Two files have the family "Shared". The name "Brand Gras" stands only inside the file of another style.
        let files = [
            ("Brand", "Brand", "Brand"), ("Brand-Bold", "Brand", "BrandGras"),
            ("First-Shared", "Shared", "Shared-1"), ("Shared-Second", "Shared", "Shared-2"), ("Other", "Other", "Other")
        ]
        for (file, family, name) in files {
            try SyntheticSFNTBuilder.makeTrueTypeFont(familyName: family, postScriptName: name)
                .write(to: folder.appendingPathComponent(file + ".ttf"))
        }
        let families = ["Brand Gras", "Brand", "Shared", "Second", "Shared Second", "Other", "Missing", "Brandy"]
        @Sendable func fonts(of families: [String], in registry: OfficeFontRegistry) -> [String: String] {
            Dictionary(uniqueKeysWithValues: families.map {
                ($0, registry.resolveFont(family: $0, bold: false, italic: false)?.postScriptName ?? "")
            })
        }
        // Each name in a registry that has not looked for anything yet.
        let alone = families.reduce(into: [String: String]()) {
            $0.merge(fonts(of: [$1], in: OfficeFontRegistry(folders: [folder]))) { $1 }
        }
        #expect(alone["Brand Gras"] == "BrandGras" && alone["Shared"] == "Shared-1")
        #expect(fonts(of: families, in: OfficeFontRegistry(folders: [folder])) == alone)
        #expect(fonts(of: families.reversed(), in: OfficeFontRegistry(folders: [folder])) == alone)
        let shared = OfficeFontRegistry(folders: [folder])
        await withTaskGroup(of: [String: String].self) { group in
            for index in 0..<16 {
                group.addTask { fonts(of: Array(families[(index % 8)...] + families[..<(index % 8)]), in: shared) }
            }
            for await result in group { #expect(result == alone) }
        }
    }
    #endif

    @Test("OfficeFontRegistry registers custom TrueType & OpenType CFF fonts and decodes quadratic & Type 2 outlines")
    func customFontRegistrationAndTrueTypeAndCFFOutlineDecoding() throws {
        let ttfAlias = "SyntheticTTFTestSans"
        let ttfData = SyntheticSFNTBuilder.makeTrueTypeFont(
            familyName: ttfAlias,
            postScriptName: "SyntheticTTFTestSans-Regular"
        )
        #expect(OfficeFontRegistry.registerFontData(ttfData, familyAlias: ttfAlias))

        let ttfFace = try #require(
            OfficeFontRegistry.shared.resolveCustomFont(family: ttfAlias, bold: false, italic: false)
        )
        #expect(ttfFace.hasTrueTypeOutlines && !ttfFace.hasCFF)
        #expect(ttfFace.unitsPerEm == 1_000)

        let ttfGID = try #require(ttfFace.glyphID(for: 0x0041))
        #expect(ttfGID == 1)
        #expect(ttfFace.advanceWidth(for: ttfGID) == 650)
        let ttfSegments = try #require(ttfFace.outlineSegments(for: ttfGID))
        #expect(ttfSegments == [
            .moveTo(x: 50, y: 0),
            .lineTo(x: 600, y: 0),
            .quadTo(cx: 325, cy: 800, x: 100, y: 500),
            .close
        ])

        let cffAlias = "SyntheticOTFCFFTestSans"
        let cffData = SyntheticSFNTBuilder.makeOpenTypeCFFFont(
            familyName: cffAlias,
            postScriptName: "SyntheticOTFCFFTestSans-Regular"
        )
        #expect(OfficeFontRegistry.shared.registerFontData(cffData, familyAlias: cffAlias))

        let cffFace = try #require(
            OfficeFontRegistry.shared.resolveCustomFont(family: cffAlias, bold: false, italic: false)
        )
        #expect(cffFace.hasCFF && !cffFace.hasTrueTypeOutlines)
        let cffGID = try #require(cffFace.glyphID(for: 0x0041))
        #expect(cffGID == 1)
        #expect(cffFace.scaledWidth1000(for: cffGID) == 620)

        let cffSegments = try #require(cffFace.outlineSegments(for: cffGID))
        #expect(cffSegments == [
            .moveTo(x: 50, y: 0),
            .lineTo(x: 450, y: 0),
            .lineTo(x: 450, y: 650),
            .cubicTo(c1x: 370, c1y: 690, c2x: 210, c2y: 650, x: 50, y: 500),
            .lineTo(x: 50, y: 0),
            .close
        ])
    }

    @Test("Numbers in a CFF font that overflow Int do not trap")
    func overflowingCFFNumbers() throws {
        let family = "SyntheticOverflowingCFF"
        let data = SyntheticSFNTBuilder.makeOpenTypeCFFFont(familyName: family, postScriptName: family, overflowing: true)
        #expect(OfficeFontRegistry.registerFontData(data, familyAlias: family))
        let style = TextStyle(fontSize: 24, fonts: FontSet(latin: family))
        let box = TextBox(TextBody("AB", style: style), frame: .pt(x: 0, y: 0, width: 100, height: 50))
        let page = OfficePage(size: .pt(width: 100, height: 50), elements: [.textBox(box)])
        #expect(try !page.export(.pdf).isEmpty)
        #expect(try !page.softwarePNGData(scale: 1).isEmpty)
    }

    @Test("OS/2 fsType decides whether a font is embedded, and whether as a subset", arguments: [
        (nil, true, true), (0x0008, true, true), (0x0004, true, true), (0x0002, false, false), (0x000A, true, true),
        (0x0200, false, false), (0x0100, true, false)
    ] as [(UInt16?, Bool, Bool)])
    func embeddingPermission(fsType: UInt16?, isEmbedded: Bool, isSubset: Bool) throws {
        let family = "SyntheticPermission\(fsType.map(String.init) ?? "None")"
        let font = SyntheticSFNTBuilder.makeTrueTypeFont(familyName: family, postScriptName: family, fsType: fsType)
        #expect(OfficeFontRegistry.registerFontData(font, familyAlias: family))
        let box = TextBox(
            TextBody("AAA", style: TextStyle(fontSize: 24, fonts: FontSet(latin: family))),
            frame: .pt(x: 0, y: 0, width: 100, height: 50)
        )
        let pdf = String(decoding: try OfficePage(size: .pt(width: 100, height: 50), elements: [.textBox(box)]).export(.pdf), as: UTF8.self)
        #expect(pdf.contains("/FontFile2") == isEmbedded)
        #expect(pdf.contains(family) == isEmbedded)
        let tagged = pdf.range(of: "/FontName /[A-Z]{6}\\+\(family)", options: .regularExpression) != nil
        #expect(tagged == isSubset)
    }

    @Test("Full and subset CFF fonts use CIDFontType0 with their own charset", arguments: [false, true])
    func pdfDrawingEmbedsOpenTypeCFFWithCIDFontType0CAndWidths(full: Bool) throws {
        let cffAlias = full ? "SyntheticFullPDFOTFCFF" : "SyntheticPDFOTFCFF"
        let psName = cffAlias + "-Regular"
        let cffData = SyntheticSFNTBuilder.makeOpenTypeCFFFont(
            familyName: cffAlias, postScriptName: psName, fsType: full ? 0x0100 : nil
        )
        #expect(OfficeFontRegistry.registerFontData(cffData, familyAlias: cffAlias))

        let style = TextStyle(
            fontSize: 24,
            color: .rgb(20, 40, 90),
            fonts: FontSet(latin: cffAlias, eastAsian: cffAlias)
        )
        let box = TextBox(
            TextBody(full ? "語BA" : "AB語", style: style),
            frame: .pt(x: 30, y: 30, width: 240, height: 80)
        )
        let page = OfficePage(
            size: OfficeSize(width: .pt(320), height: .pt(180)),
            elements: [.textBox(box)]
        )

        let pdfBytes = try PDFDrawing.render([page])
        #expect(pdfBytes.starts(with: Data("%PDF-1.4".utf8)))

        let pdfLatin1 = String(pdfBytes.map { Character(UnicodeScalar($0)) })
        #expect(pdfLatin1.contains("/Subtype /CIDFontType0"))
        #expect(pdfLatin1.contains("/Subtype /CIDFontType0C"))
        #expect(pdfLatin1.contains("/Encoding /Identity-H"))
        #expect(pdfLatin1.contains("/ToUnicode"))
        let baseFontPattern = "/BaseFont /[A-Z]{6}\\+" + NSRegularExpression.escapedPattern(for: psName)
        #expect(!pdfLatin1.contains("/CIDToGIDMap"))
        if full {
            #expect(pdfLatin1.contains("/BaseFont /" + psName))
            #expect(pdfLatin1.range(of: baseFontPattern, options: .regularExpression) == nil)
        } else {
            #expect(pdfLatin1.range(of: baseFontPattern, options: .regularExpression) != nil)
        }
        #expect(pdfLatin1.contains("/W [ 1 [620] 2 [640] 3 [1000] ]"))
    }

    @Test("SoftwarePagePainter renders presets, custom Bezier/arc paths, linear/radial gradients, and arrowheads")
    func softwarePagePainterRendersGeometryGradientsAndArrowheads() throws {
        let linearGrad = OfficeFillStyle.linearGradient(
            stops: [
                GradientStop(position: 0.0, color: .rgb(220, 38, 38)),
                GradientStop(position: 1.0, color: .rgb(37, 99, 235))
            ],
            angleDegrees: 0
        )
        let radialGrad = OfficeFillStyle.radialGradient(
            stops: [
                GradientStop(position: 0.0, color: .rgb(16, 185, 129)),
                GradientStop(position: 1.0, color: .rgb(15, 23, 42))
            ],
            centerX: 0.5,
            centerY: 0.5
        )
        let customGeom = CustomGeometry(
            paths: [
                CustomPath(
                    width: 100,
                    height: 80,
                    commands: [
                        .moveTo(x: 10, y: 10),
                        .lineTo(x: 70, y: 10),
                        .arcTo(wR: 20, hR: 20, stAng: "3cd4", swAng: "cd4"),
                        .quadBezTo(control: GeometryPoint(x: 90, y: 75), end: GeometryPoint(x: 50, y: 75)),
                        .cubicBezTo(
                            control1: GeometryPoint(x: 25, y: 75),
                            control2: GeometryPoint(x: 10, y: 55),
                            end: GeometryPoint(x: 10, y: 30)
                        ),
                        .close
                    ]
                )
            ]
        )

        let elements: [PageElement] = [
            .shape(AutoShape(
                .star5,
                frame: .pt(x: 10, y: 10, width: 90, height: 80),
                fill: linearGrad,
                stroke: OfficeStrokeStyle(width: .pt(2), color: .black)
            )),
            .shape(AutoShape(
                customGeometry: customGeom,
                frame: .pt(x: 120, y: 10, width: 100, height: 80),
                fill: radialGrad,
                stroke: OfficeStrokeStyle(width: .pt(2), color: .rgb(245, 158, 11))
            )),
            .connector(Connector(
                from: OfficePoint(x: .pt(20), y: .pt(125)),
                to: OfficePoint(x: .pt(210), y: .pt(125)),
                stroke: OfficeStrokeStyle(
                    width: .pt(3),
                    color: .rgb(124, 58, 237),
                    headArrow: .diamond,
                    tailArrow: .triangle
                )
            ))
        ]

        let page = OfficePage(size: OfficeSize(width: .pt(240), height: .pt(160)), elements: elements)
        let pngBytes = try page.softwarePNGData(scale: 1)
        let decoded = try PNGCodec.decode(pngBytes)
        #expect(decoded.width == 240 && decoded.height == 160)
        let decodedRGBA = Self.rgbaBytes(from: decoded)

        let nonWhitePixels = Self.countNonWhitePixels(in: decodedRGBA)
        #expect(nonWhitePixels > 2_500)

        // Verify radial gradient center (170, 50) differs in color from outer corner region (135, 25)
        let centerRGB = Self.pixelRGB(in: decodedRGBA, width: 240, x: 170, y: 50)
        let edgeRGB = Self.pixelRGB(in: decodedRGBA, width: 240, x: 135, y: 25)
        #expect(centerRGB.1 > edgeRGB.1)

        // Verify connector arrowhead ink near tail tip around (205, 125)
        let arrowInk = Self.countNonWhiteInRegion(
            rgba: decodedRGBA, width: 240, minX: 190, minY: 115, maxX: 215, maxY: 135
        )
        #expect(arrowInk > 15)
    }

    @Test("A font registered after a failed lookup is used by later lookups")
    func registeringFontInvalidatesMemoizedLookup() {
        let family = "LateRegisteredFamily"
        let before = OfficeFontRegistry.shared.resolveFont(family: family, bold: false, italic: false)
        #expect(before?.familyName != family)
        let data = SyntheticSFNTBuilder.makeTrueTypeFont(familyName: family, postScriptName: "\(family)-Regular")
        #expect(OfficeFontRegistry.registerFontData(data))
        let after = OfficeFontRegistry.shared.resolveFont(family: family, bold: false, italic: false)
        #expect(after?.familyName == family)
    }

    #if os(macOS)
    @Test("A lookup sees families that a later lookup loaded from disk")
    func loadingFontFileInvalidatesMemoizedLookup() {
        let registry = OfficeFontRegistry.shared
        _ = registry.resolveFont(family: "Heiti SC", bold: false, italic: false)
        _ = registry.resolveFont(family: "STHeiti", bold: false, italic: false)
        let memoized = registry.resolveFont(family: "Heiti SC", bold: false, italic: false)
        let fresh = registry.resolveFont(family: "HEITI  SC", bold: false, italic: false)
        #expect(memoized?.postScriptName == fresh?.postScriptName)
    }
    #endif

    @Test("SoftwarePagePainter wraps CJK/Latin text, normalizes NFD->NFC, skips U+200B/U+FE0F, and keeps flipped shape text upright")
    func softwarePagePainterTextWrappingNFDZeroWidthAndUprightFlippedText() throws {
        let alias = "SyntheticSoftwareTextTTF"
        let ttfData = SyntheticSFNTBuilder.makeTrueTypeFont(
            familyName: alias,
            postScriptName: "SyntheticSoftwareTextTTF-Regular"
        )
        #expect(OfficeFontRegistry.registerFontData(ttfData, familyAlias: alias))
        let face = try #require(
            OfficeFontRegistry.shared.resolveCustomFont(family: alias, bold: false, italic: false)
        )

        // 1. NFD ("e" + U+0301) -> NFC (U+00E9) & Zero-width skipping (U+200B, U+FE0F)
        #expect(OfficeFontRegistry.isZeroWidthIgnorable(0x200B))
        #expect(OfficeFontRegistry.isZeroWidthIgnorable(0xFE0F))
        let shaped = OfficeFontRegistry.shared.shapeText(
            "e\u{0301}\u{200B}A\u{FE0F}",
            primary: face,
            bold: false,
            italic: false
        )
        #expect(shaped.count == 2)
        if case .resolved(let s0, let g0) = shaped[0], case .resolved(let s1, let g1) = shaped[1] {
            #expect(s0 == 0x00E9 && g0.glyphID == 2)
            #expect(s1 == 0x0041 && g1.glyphID == 1)
        } else {
            Issue.record("Expected NFD -> NFC and zero-width skipped tokens to resolve cleanly")
        }

        let style = TextStyle(fontSize: 22, color: .rgb(15, 23, 42), fonts: FontSet(latin: alias, eastAsian: alias))
        let size = OfficeSize(width: .pt(160), height: .pt(120))
        let textFrame = OfficeFrame.pt(x: 12, y: 12, width: 120, height: 60)
        let nfdBox = TextBox(TextBody("e\u{0301}\u{200B}A\u{FE0F}", style: style), frame: textFrame)
        let nfcBox = TextBox(TextBody("\u{00E9}A", style: style), frame: textFrame)
        let nfdPage = OfficePage(size: size, elements: [.textBox(nfdBox)])
        let nfcPage = OfficePage(size: size, elements: [.textBox(nfcBox)])
        let nfdRGBA = try nfdPage.softwareRasterize(scale: 1).toRGBABytes()
        let nfcRGBA = try nfcPage.softwareRasterize(scale: 1).toRGBABytes()
        #expect(nfdRGBA == nfcRGBA)
        #expect(Self.countNonWhitePixels(in: nfcRGBA) > 30)

        // 2. Wrapped multi-line CJK + Latin text inside narrow frame
        let wrappedBody = TextBody(
            "AA漢漢AA漢漢AA漢漢",
            style: style,
            insets: .zero
        )
        let wrappedPage = OfficePage(
            size: OfficeSize(width: .pt(120), height: .pt(140)),
            elements: [.textBox(TextBox(wrappedBody, frame: .pt(x: 10, y: 10, width: 58, height: 120)))]
        )
        let wrappedPNG = try wrappedPage.softwarePNGData(scale: 1)
        let wrappedDecoded = try PNGCodec.decode(wrappedPNG)
        let wrappedRGBA = Self.rgbaBytes(from: wrappedDecoded)
        let topLineInk = Self.countNonWhiteInRegion(
            rgba: wrappedRGBA, width: 120, minX: 10, minY: 10, maxX: 80, maxY: 36
        )
        let lowerLineInk = Self.countNonWhiteInRegion(
            rgba: wrappedRGBA, width: 120, minX: 10, minY: 42, maxX: 80, maxY: 115
        )
        #expect(topLineInk > 20 && lowerLineInk > 20)

        // 3. Flipped shape (flipH + flipV) renders upright unmirrored text
        let uprightShape = AutoShape(
            .rectangle,
            frame: .pt(x: 20, y: 20, width: 100, height: 60),
            fill: .none,
            text: TextBody("A", style: style, insets: .zero),
            isFlippedHorizontally: false,
            isFlippedVertically: false
        )
        let flippedShape = AutoShape(
            .rectangle,
            frame: .pt(x: 20, y: 20, width: 100, height: 60),
            fill: .none,
            text: TextBody("A", style: style, insets: .zero),
            isFlippedHorizontally: true,
            isFlippedVertically: true
        )
        let uprightPage = OfficePage(size: size, elements: [.shape(uprightShape)])
        let flippedPage = OfficePage(size: size, elements: [.shape(flippedShape)])
        let uprightRGBA = try uprightPage.softwareRasterize(scale: 1).toRGBABytes()
        let flippedRGBA = try flippedPage.softwareRasterize(scale: 1).toRGBABytes()
        #expect(uprightRGBA == flippedRGBA)
    }

    // MARK: - Pixel Inspection Helpers

    private static func rgbaBytes(from img: PNGDecodedImage) -> [UInt8] {
        let pixelCount = img.width * img.height
        var rgba = [UInt8](repeating: 255, count: pixelCount * 4)
        let colors = Array(img.colorData)
        let alphas = img.alphaData.map(Array.init)
        for p in 0..<pixelCount {
            if img.colorComponents == 1 {
                let g = colors[p]
                rgba[p * 4] = g
                rgba[p * 4 + 1] = g
                rgba[p * 4 + 2] = g
            } else {
                rgba[p * 4] = colors[p * 3]
                rgba[p * 4 + 1] = colors[p * 3 + 1]
                rgba[p * 4 + 2] = colors[p * 3 + 2]
            }
            if let alphas {
                rgba[p * 4 + 3] = alphas[p]
            }
        }
        return rgba
    }

    private static func countNonWhitePixels(in rgba: [UInt8]) -> Int {
        var count = 0
        var idx = 0
        while idx + 3 < rgba.count {
            if rgba[idx] < 250 || rgba[idx + 1] < 250 || rgba[idx + 2] < 250 {
                count += 1
            }
            idx += 4
        }
        return count
    }

    private static func pixelRGB(in rgba: [UInt8], width: Int, x: Int, y: Int) -> (UInt8, UInt8, UInt8) {
        let off = (y * width + x) * 4
        return (rgba[off], rgba[off + 1], rgba[off + 2])
    }

    private static func countNonWhiteInRegion(
        rgba: [UInt8], width: Int, minX: Int, minY: Int, maxX: Int, maxY: Int
    ) -> Int {
        var count = 0
        for py in minY..<maxY {
            for px in minX..<maxX {
                let off = (py * width + px) * 4
                if rgba[off] < 250 || rgba[off + 1] < 250 || rgba[off + 2] < 250 {
                    count += 1
                }
            }
        }
        return count
    }
}

// MARK: - Synthetic SFNT TrueType & OpenType CFF ('OTTO') Font Builders

enum SyntheticSFNTBuilder {
    /// `fsType` adds an OS/2 table with these embedding permissions.
    /// `moreNames` go into the name table by their ID.
    static func makeTrueTypeFont(
        familyName: String, postScriptName: String, fsType: UInt16? = nil, moreNames: [(UInt16, String)] = []
    ) -> Data {
        let head = makeHeadTable(indexToLocFormat: 1)
        let hhea = makeHheaTable(numHMetrics: 4)
        let maxp = makeMaxpTable(isCFF: false, numGlyphs: 4)
        let hmtx = makeHmtxTable(widths: [500, 650, 600, 1_000])
        let cmap = makeCmapFormat12(mappings: [
            (0x0041, 1), // 'A'
            (0x00E9, 2), // 'é' (NFC target of "e" + U+0301)
            (0x6F22, 3)  // '漢'
        ])
        let name = makeNameTable(familyName: familyName, postScriptName: postScriptName, more: moreNames)

        let g0: [UInt8] = []
        let g1 = makeQuadraticGlyphA()
        let g2 = makeBoxTrueTypeGlyph(xMin: 40, yMin: 0, xMax: 560, yMax: 720)
        let g3 = makeBoxTrueTypeGlyph(xMin: 40, yMin: 0, xMax: 920, yMax: 760)
        let glyphs = [g0, g1, g2, g3]

        var glyf = [UInt8]()
        var loca = [UInt8]()
        for glyph in glyphs {
            putU32(&loca, UInt32(glyf.count))
            glyf.append(contentsOf: glyph)
            while glyf.count % 4 != 0 { glyf.append(0) }
        }
        putU32(&loca, UInt32(glyf.count))

        let permissions = permissionTables(fsType)
        return packSFNT(
            version: 0x0001_0000,
            tables: permissions + [
                (tag("cmap"), cmap),
                (tag("glyf"), glyf),
                (tag("head"), head),
                (tag("hhea"), hhea),
                (tag("hmtx"), hmtx),
                (tag("loca"), loca),
                (tag("maxp"), maxp),
                (tag("name"), name)
            ]
        )
    }

    /// TrueType face with composite glyphs: gid 3 = box gid 1 at XY offset (10, 20) plus box gid 2
    /// point-matched (child point 0 onto parent point 2); gid 5 = composite of unused box gid 4.
    /// `cmap`: 'A' -> 3, 'B' -> 5.
    static func makeCompositeTrueTypeFont(familyName: String, postScriptName: String) -> Data {
        func composite(_ components: [(flags: UInt16, gid: UInt16, args: [UInt8])]) -> [UInt8] {
            var g = [UInt8]()
            putI16(&g, -1)
            putI16(&g, 0); putI16(&g, 0); putI16(&g, 200); putI16(&g, 200)
            for component in components {
                putU16(&g, component.flags)
                putU16(&g, component.gid)
                g.append(contentsOf: component.args)
            }
            return g
        }
        let glyphs: [[UInt8]] = [
            [],
            makeBoxTrueTypeGlyph(xMin: 0, yMin: 0, xMax: 100, yMax: 100),
            makeBoxTrueTypeGlyph(xMin: 0, yMin: 0, xMax: 50, yMax: 50),
            composite([
                (flags: 0x0001 | 0x0002 | 0x0020, gid: 1, args: [0x00, 0x0A, 0x00, 0x14]),
                (flags: 0x0000, gid: 2, args: [0x02, 0x00])
            ]),
            makeBoxTrueTypeGlyph(xMin: 0, yMin: 0, xMax: 900, yMax: 900),
            composite([(flags: 0x0002, gid: 4, args: [0x05, 0x05])])
        ]
        return packGlyphs(
            glyphs, characters: [(0x0041, 3), (0x0042, 5)], widths: [500, 600, 600, 700, 900, 900],
            familyName: familyName, postScriptName: postScriptName
        )
    }

    /// Glyphs 1 to 15 each consist of eight copies of the next one, so 'A' would have 8^15 boxes.
    static func makeNestedTrueTypeFont(familyName: String, postScriptName: String) -> Data {
        var glyphs: [[UInt8]] = [[]]
        for next in UInt16(2)...16 {
            var glyph = [UInt8]()
            for value: Int16 in [-1, 0, 0, 100, 100] { putI16(&glyph, value) }
            for copy in 0..<8 {
                putU16(&glyph, copy < 7 ? 0x0022 : 0x0002)
                putU16(&glyph, next)
                glyph += [1, 1]
            }
            glyphs.append(glyph)
        }
        glyphs.append(makeBoxTrueTypeGlyph(xMin: 0, yMin: 0, xMax: 100, yMax: 100))
        return packGlyphs(
            glyphs, characters: [(0x0041, 1)], widths: Array(repeating: 500, count: glyphs.count),
            familyName: familyName, postScriptName: postScriptName
        )
    }

    private static func packGlyphs(
        _ glyphs: [[UInt8]], characters: [(UInt32, UInt32)], widths: [UInt16], familyName: String, postScriptName: String
    ) -> Data {
        var glyf = [UInt8]()
        var loca = [UInt8]()
        for glyph in glyphs {
            putU32(&loca, UInt32(glyf.count))
            glyf.append(contentsOf: glyph)
            while glyf.count % 4 != 0 { glyf.append(0) }
        }
        putU32(&loca, UInt32(glyf.count))
        return packSFNT(
            version: 0x0001_0000,
            tables: [
                (tag("cmap"), makeCmapFormat12(mappings: characters)),
                (tag("glyf"), glyf),
                (tag("head"), makeHeadTable(indexToLocFormat: 1)),
                (tag("hhea"), makeHheaTable(numHMetrics: UInt16(glyphs.count))),
                (tag("hmtx"), makeHmtxTable(widths: widths)),
                (tag("loca"), loca),
                (tag("maxp"), makeMaxpTable(isCFF: false, numGlyphs: UInt16(glyphs.count))),
                (tag("name"), makeNameTable(familyName: familyName, postScriptName: postScriptName))
            ]
        )
    }

    private static func permissionTables(_ fsType: UInt16?) -> [(UInt32, [UInt8])] {
        guard let fsType else { return [] }
        var table = [UInt8](repeating: 0, count: 8)
        putU16(&table, fsType)
        return [(tag("OS/2"), table)]
    }

    /// `overflowing` gives 'B' and the Private DICT numbers that no integer can hold.
    static func makeOpenTypeCFFFont(
        familyName: String, postScriptName: String, overflowing: Bool = false, fsType: UInt16? = nil
    ) -> Data {
        let head = makeHeadTable(indexToLocFormat: 0)
        let hhea = makeHheaTable(numHMetrics: 4)
        let maxp = makeMaxpTable(isCFF: true, numGlyphs: 4)
        let hmtx = makeHmtxTable(widths: [500, 620, 640, 1_000])
        let cmap = makeCmapFormat12(mappings: [
            (0x0041, 1), // 'A'
            (0x0042, 2), // 'B'
            (0x8A9E, 3)  // '語'
        ])
        let name = makeNameTable(familyName: familyName, postScriptName: postScriptName)
        let cff = makeCFFTableBytes(postScriptName: postScriptName, overflowing: overflowing)

        return packSFNT(
            version: 0x4F54_544F, // 'OTTO'
            tables: permissionTables(fsType) + [
                (tag("CFF "), cff),
                (tag("cmap"), cmap),
                (tag("head"), head),
                (tag("hhea"), hhea),
                (tag("hmtx"), hmtx),
                (tag("maxp"), maxp),
                (tag("name"), name)
            ]
        )
    }

    private static func makeCFFTableBytes(postScriptName: String, overflowing: Bool) -> [UInt8] {
        let header: [UInt8] = [1, 0, 4, 1]
        let nameIndex = buildCFFIndex([Array(postScriptName.utf8)])
        let stringIndex: [UInt8] = [0, 0]
        let globalSubrIndex: [UInt8] = [0, 0]

        // Local Subr 0: rrcurveto (-80, 40, -160, -40, -160, -150) + return (11)
        let subr0Chunks: [[UInt8]] = [
            t2Int(-80), t2Int(40), t2Int(-160), t2Int(-40), t2Int(-160), t2Int(-150), [8, 11]
        ]
        let localSubrIndex = buildCFFIndex([subr0Chunks.flatMap { $0 }])

        let csNotdef: [UInt8] = [14]
        // GID 1 ('A'): rmoveto(21), hlineto(6), vlineto(7), callsubr(10 -> subr0 rrcurveto), vlineto(7), endchar(14)
        let csAChunks: [[UInt8]] = [
            t2Int(50), t2Int(0), [21],
            t2Int(400), [6],
            t2Int(650), [7],
            t2Int(-107), [10],
            t2Int(-500), [7],
            [14]
        ]
        let csA = csAChunks.flatMap { $0 }
        // 32767, squared twelve times over (dup mul), then used as a subroutine, index, roll and seac operand.
        var huge: [UInt8] = [28, 0x7F, 0xFF]
        for _ in 0..<12 { huge += [12, 27, 12, 24] }
        let undefined: [UInt8] = [huge, huge, [12, 11]].flatMap { $0 }
        let overflowingChunks: [[UInt8]] = [
            huge, [10], undefined, [12, 29], huge, undefined, [12, 30], huge, [12, 21],
            huge, huge, [21], huge, undefined, huge, huge, [14]
        ]
        let csB: [UInt8] = overflowing
            ? overflowingChunks.flatMap { $0 } : makeCFFBoxCharString(x: 50, y: 0, width: 500, height: 700)
        let csC = makeCFFBoxCharString(x: 40, y: 0, width: 900, height: 760)
        let charStringsIndex = buildCFFIndex([csNotdef, csA, csB, csC])

        // Top DICT payload uses fixed 5-byte Int32 operands:
        // charStringsOffset (5B) + op 17 (1B) + privateSize (5B) + privateOffset (5B) + op 18 (1B) = 17 bytes.
        // buildCFFIndex with 1 item of 17 bytes is always 2 + 1 + 4 + 17 = 24 bytes.
        let topDictIndexSize = 24
        let charStringsOffset = header.count + nameIndex.count + topDictIndexSize
            + stringIndex.count + globalSubrIndex.count
        let privateOffset = charStringsOffset + charStringsIndex.count
        // Subrs relative offset = 6, or the real number 1e999.
        let privateDict: [UInt8] = overflowing ? [139, 30, 0x1B, 0x99, 0x9F, 19] : cffInt32(6) + [19]

        let topDictChunks: [[UInt8]] = [
            cffInt32(charStringsOffset), [17], cffInt32(privateDict.count), cffInt32(privateOffset), [18]
        ]
        let topDictIndex = buildCFFIndex([topDictChunks.flatMap { $0 }])

        var out = [UInt8]()
        out.append(contentsOf: header)
        out.append(contentsOf: nameIndex)
        out.append(contentsOf: topDictIndex)
        out.append(contentsOf: stringIndex)
        out.append(contentsOf: globalSubrIndex)
        out.append(contentsOf: charStringsIndex)
        out.append(contentsOf: privateDict)
        out.append(contentsOf: localSubrIndex)
        return out
    }

    private static func makeCFFBoxCharString(x: Int, y: Int, width: Int, height: Int) -> [UInt8] {
        let chunks: [[UInt8]] = [
            t2Int(x), t2Int(y), [21],
            t2Int(width), [6],
            t2Int(height), [7],
            t2Int(-width), [6],
            [14]
        ]
        return chunks.flatMap { $0 }
    }

    private static func buildCFFIndex(_ items: [[UInt8]]) -> [UInt8] {
        guard !items.isEmpty else { return [0, 0] }
        var out = [UInt8]()
        putU16(&out, UInt16(items.count))
        out.append(2) // offSize = 2
        var cur = 1
        putU16(&out, UInt16(cur))
        for item in items {
            cur += item.count
            putU16(&out, UInt16(cur))
        }
        for item in items {
            out.append(contentsOf: item)
        }
        return out
    }

    private static func cffInt32(_ val: Int) -> [UInt8] {
        let u = UInt32(bitPattern: Int32(val))
        return [
            29,
            UInt8((u >> 24) & 0xFF),
            UInt8((u >> 16) & 0xFF),
            UInt8((u >> 8) & 0xFF),
            UInt8(u & 0xFF)
        ]
    }

    private static func t2Int(_ val: Int) -> [UInt8] {
        if (-107...107).contains(val) {
            return [UInt8(val + 139)]
        }
        let u = UInt16(bitPattern: Int16(val))
        return [28, UInt8((u >> 8) & 0xFF), UInt8(u & 0xFF)]
    }

    private static func makeQuadraticGlyphA() -> [UInt8] {
        var g = [UInt8]()
        putI16(&g, 1) // 1 contour
        putI16(&g, 50); putI16(&g, 0); putI16(&g, 600); putI16(&g, 800)
        putU16(&g, 3) // endPtsOfContours = [3] (4 points)
        putU16(&g, 0) // instructionLength = 0
        // Flags: on-curve, on-curve, off-curve quadratic control, on-curve (16-bit signed deltas)
        g.append(contentsOf: [0x01, 0x01, 0x00, 0x01])
        // X deltas: 50, +550 (600), -275 (325), -225 (100)
        for dx: Int16 in [50, 550, -275, -225] { putI16(&g, dx) }
        // Y deltas: 0, +0 (0), +800 (800), -300 (500)
        for dy: Int16 in [0, 0, 800, -300] { putI16(&g, dy) }
        return g
    }

    private static func makeBoxTrueTypeGlyph(
        xMin: Int16, yMin: Int16, xMax: Int16, yMax: Int16
    ) -> [UInt8] {
        var g = [UInt8]()
        putI16(&g, 1)
        putI16(&g, xMin); putI16(&g, yMin); putI16(&g, xMax); putI16(&g, yMax)
        putU16(&g, 3)
        putU16(&g, 0)
        g.append(contentsOf: [0x01, 0x01, 0x01, 0x01])
        for dx: Int16 in [xMin, xMax - xMin, 0, xMin - xMax] { putI16(&g, dx) }
        for dy: Int16 in [yMin, 0, yMax - yMin, yMin - yMax] { putI16(&g, dy) }
        return g
    }

    private static func makeHeadTable(indexToLocFormat: Int16) -> [UInt8] {
        var b = [UInt8](repeating: 0, count: 54)
        b[0] = 0; b[1] = 1
        b[12] = 0x5F; b[13] = 0x0F; b[14] = 0x3C; b[15] = 0xF5
        b[18] = 0x03; b[19] = 0xE8 // unitsPerEm = 1000
        let yMin = UInt16(bitPattern: Int16(-200))
        b[38] = UInt8(yMin >> 8); b[39] = UInt8(yMin & 0xFF)
        b[40] = 0x03; b[41] = 0xDE // xMax = 990
        b[42] = 0x03; b[43] = 0x20 // yMax = 800
        let fmt = UInt16(bitPattern: indexToLocFormat)
        b[50] = UInt8(fmt >> 8); b[51] = UInt8(fmt & 0xFF)
        return b
    }

    private static func makeHheaTable(numHMetrics: UInt16) -> [UInt8] {
        var b = [UInt8](repeating: 0, count: 36)
        b[1] = 1
        b[4] = 0x03; b[5] = 0x20 // ascent = 800
        let desc = UInt16(bitPattern: Int16(-200))
        b[6] = UInt8(desc >> 8); b[7] = UInt8(desc & 0xFF)
        b[8] = 0x00; b[9] = 0x64 // lineGap = 100
        b[34] = UInt8(numHMetrics >> 8); b[35] = UInt8(numHMetrics & 0xFF)
        return b
    }

    private static func makeMaxpTable(isCFF: Bool, numGlyphs: UInt16) -> [UInt8] {
        var b = [UInt8]()
        putU32(&b, isCFF ? 0x0000_5000 : 0x0001_0000)
        putU16(&b, numGlyphs)
        if !isCFF {
            b.append(contentsOf: [UInt8](repeating: 0, count: 26))
        }
        return b
    }

    private static func makeHmtxTable(widths: [UInt16]) -> [UInt8] {
        var b = [UInt8]()
        for w in widths {
            putU16(&b, w)
            putI16(&b, 40)
        }
        return b
    }

    private static func makeCmapFormat12(mappings: [(UInt32, UInt32)]) -> [UInt8] {
        let sorted = mappings.sorted { $0.0 < $1.0 }
        var b = [UInt8]()
        putU16(&b, 0) // version
        putU16(&b, 1) // numTables = 1
        putU16(&b, 3) // platformID = 3 (Windows)
        putU16(&b, 10) // encodingID = 10 (UCS-4)
        putU32(&b, 12) // subtableOffset = 12

        let subLen = UInt32(16 + sorted.count * 12)
        putU16(&b, 12) // format 12
        putU16(&b, 0)
        putU32(&b, subLen)
        putU32(&b, 0)
        putU32(&b, UInt32(sorted.count))
        for (scalar, gid) in sorted {
            putU32(&b, scalar)
            putU32(&b, scalar)
            putU32(&b, gid)
        }
        return b
    }

    private static func makeNameTable(familyName: String, postScriptName: String, more: [(UInt16, String)] = []) -> [UInt8] {
        // Platform 1 is Mac Roman.
        let names = ([(1, familyName), (6, postScriptName)] + more).sorted { $0.0 < $1.0 }
        var b = [UInt8]()
        putU16(&b, 0) // format 0
        putU16(&b, UInt16(names.count))
        putU16(&b, UInt16(6 + names.count * 12)) // where the text starts
        var text = [UInt8]()
        for (id, name) in names {
            for value in [1, 0, 0, id, UInt16(name.utf8.count), UInt16(text.count)] { putU16(&b, value) }
            text += Array(name.utf8)
        }
        b += text
        return b
    }

    private static func packSFNT(version: UInt32, tables: [(UInt32, [UInt8])]) -> Data {
        let sorted = tables.sorted { $0.0 < $1.0 }
        let numT = sorted.count
        var entrySel = 0
        var searchRange = 16
        while searchRange * 2 <= numT * 16 {
            searchRange *= 2
            entrySel += 1
        }
        let rangeShift = max(0, numT * 16 - searchRange)
        let dirSize = 12 + numT * 16

        var out = [UInt8]()
        putU32(&out, version)
        putU16(&out, UInt16(numT))
        putU16(&out, UInt16(searchRange))
        putU16(&out, UInt16(entrySel))
        putU16(&out, UInt16(rangeShift))

        var payload = [UInt8]()
        for (tTag, bytes) in sorted {
            let offset = dirSize + payload.count
            var padded = bytes
            while padded.count % 4 != 0 { padded.append(0) }
            putU32(&out, tTag)
            putU32(&out, tableChecksum(padded))
            putU32(&out, UInt32(offset))
            putU32(&out, UInt32(bytes.count))
            payload.append(contentsOf: padded)
        }
        out.append(contentsOf: payload)
        return Data(out)
    }

    private static func tableChecksum(_ padded: [UInt8]) -> UInt32 {
        var sum: UInt32 = 0
        var idx = 0
        while idx + 3 < padded.count {
            let word = (UInt32(padded[idx]) << 24)
                | (UInt32(padded[idx + 1]) << 16)
                | (UInt32(padded[idx + 2]) << 8)
                | UInt32(padded[idx + 3])
            sum &+= word
            idx += 4
        }
        return sum
    }

    private static func tag(_ str: String) -> UInt32 {
        let b = Array(str.utf8)
        return (UInt32(b[0]) << 24) | (UInt32(b[1]) << 16) | (UInt32(b[2]) << 8) | UInt32(b[3])
    }

    private static func putU16(_ out: inout [UInt8], _ val: UInt16) {
        out.append(UInt8((val >> 8) & 0xFF))
        out.append(UInt8(val & 0xFF))
    }

    private static func putI16(_ out: inout [UInt8], _ val: Int16) {
        putU16(&out, UInt16(bitPattern: val))
    }

    private static func putU32(_ out: inout [UInt8], _ val: UInt32) {
        out.append(UInt8((val >> 24) & 0xFF))
        out.append(UInt8((val >> 16) & 0xFF))
        out.append(UInt8((val >> 8) & 0xFF))
        out.append(UInt8(val & 0xFF))
    }
}
