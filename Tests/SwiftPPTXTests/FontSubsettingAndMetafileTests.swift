import Foundation
import Testing
import SwiftOfficeCore
@testable import SwiftOfficeRender
@testable import SwiftPPTX

#if os(WASI)
/// A time limit there always waits until it is over, because one thread runs both.
private let stopsEndlessLoops = ConditionTrait.enabled(if: true)
#else
private let stopsEndlessLoops = TimeLimitTrait.timeLimit(.minutes(15))
#endif

@Suite("Retain-GID TrueType subsetting, composite point matching, glyph cache, and TA_UPDATECP")
struct FontSubsettingAndMetafileTests {
    private static let alias = "SyntheticCompositeTTF"
    private static let psName = "SyntheticCompositeTTF-Regular"

    private static func compositeFace() throws -> SFNTFontFace {
        let data = SyntheticSFNTBuilder.makeCompositeTrueTypeFont(familyName: alias, postScriptName: psName)
        return try #require(SFNTFontFace.parseFaces(from: data, familyAlias: alias).first)
    }

    private static func glyphRanges(in font: Data) throws -> [Range<Int>] {
        var tables: [UInt32: (offset: Int, length: Int)] = [:]
        for index in 0..<Int(SFNTFontFace.u16BE(font, 4)) {
            let record = 12 + index * 16
            tables[SFNTFontFace.u32BE(font, record)] = (
                Int(SFNTFontFace.u32BE(font, record + 8)), Int(SFNTFontFace.u32BE(font, record + 12))
            )
        }
        let head = try #require(tables[TrueTypeSubsetter.tagValue("head")])
        let loca = try #require(tables[TrueTypeSubsetter.tagValue("loca")])
        let isShort = SFNTFontFace.u16BE(font, head.offset + 50) == 0
        let count = loca.length / (isShort ? 2 : 4)
        let offsets = (0..<count).map { (index: Int) -> Int in
            isShort
                ? Int(SFNTFontFace.u16BE(font, loca.offset + index * 2)) * 2
                : Int(SFNTFontFace.u32BE(font, loca.offset + index * 4))
        }
        let glyf = try #require(tables[TrueTypeSubsetter.tagValue("glyf")])
        return (0..<(count - 1)).map { (glyf.offset + offsets[$0])..<(glyf.offset + offsets[$0 + 1]) }
    }

    @Test func subsetKeepsGlyphIDsAndCompositeClosureAndDropsTheRest() throws {
        let face = try Self.compositeFace()
        let full = try #require(face.standaloneTrueTypeData())
        let subset = try #require(face.subsetTrueTypeData(usedGlyphIDs: [3]))

        #expect(SFNTFontFace.computeOpenTypeChecksum(subset) == 0xB1B0_AFBA)
        let tags = (0..<Int(SFNTFontFace.u16BE(subset, 4))).map { SFNTFontFace.u32BE(subset, 12 + $0 * 16) }
        #expect(Set(tags) == Set(["cmap", "glyf", "head", "hhea", "hmtx", "loca", "maxp"].map(TrueTypeSubsetter.tagValue)))
        let reparsed = try #require(SFNTFontFace.parseFaces(from: subset).first)
        #expect(reparsed.outlineSegments(for: 3) != nil)

        let original = try Self.glyphRanges(in: full)
        let kept = try Self.glyphRanges(in: subset)
        #expect(kept.count == 6, "glyph count (and therefore every GID) is unchanged")
        #expect(kept.map(\.isEmpty) == [true, false, false, false, true, true])
        for gid in 1...3 {
            #expect(subset[kept[gid]] == full[original[gid]], "retained glyph \(gid) is byte-identical")
        }
        #expect(subset.count < full.count)
    }

    @Test("Compound glyphs that consist of each other take little time and memory", stopsEndlessLoops)
    func nestedCompoundGlyphsAreBounded() throws {
        let data = SyntheticSFNTBuilder.makeNestedTrueTypeFont(familyName: "Nested", postScriptName: "Nested")
        let face = try #require(SFNTFontFace.parseFaces(from: data).first)
        let segments = try #require(face.outlineSegments(for: 1))
        #expect(!segments.isEmpty)
        #expect(segments.count < 100_000)
    }

    @Test func componentWalkerFollowsMoreComponentsAndArgumentSizes() {
        // Two components: word args + scale, then byte args (last).
        let glyph: [UInt8] = [0xFF, 0xFF, 0, 0, 0, 0, 0, 0, 0, 0,
                              0x00, 0x29, 0x00, 0x07, 0, 1, 0, 2, 0x40, 0x00,
                              0x00, 0x00, 0x00, 0x09, 3, 4]
        #expect(TrueTypeSubsetter.componentGlyphIDs(glyf: glyph, start: 0, end: glyph.count) == [7, 9])
    }

    @Test func compositePointMatchingAlignsChildPointToParentPoint() throws {
        let segments = try #require(try Self.compositeFace().outlineSegments(for: 3))
        let moves = segments.compactMap { segment -> CanvasPoint? in
            if case .moveTo(let x, let y) = segment { return CanvasPoint(x: x, y: y) }
            return nil
        }
        // First component placed by XY offset (10, 20); its point 2 is (110, 120), where the second
        // component's point 0 must land.
        #expect(moves == [CanvasPoint(x: 10, y: 20), CanvasPoint(x: 110, y: 120)])
    }

    @Test func glyphOutlinesAreMemoizedPerFace() throws {
        let face = try Self.compositeFace()
        let first = face.outlineSegments(for: 1)
        #expect(face.outlineSegments(for: 1) == first)
        #expect(face.outlineSegments(for: 99) == nil)
        #expect(face.outlineSegments(for: 99) == nil, "misses are cached too")
    }

    @Test func pdfEmbedsSubsetTrueTypeFont() throws {
        let data = SyntheticSFNTBuilder.makeCompositeTrueTypeFont(familyName: Self.alias, postScriptName: Self.psName)
        #expect(OfficeFontRegistry.registerFontData(data, familyAlias: Self.alias))
        let style = TextStyle(fontSize: 24, fonts: FontSet(latin: Self.alias, eastAsian: Self.alias))
        let page = OfficePage(
            size: OfficeSize(width: .pt(200), height: .pt(100)),
            elements: [.textBox(TextBox(TextBody("A", style: style), frame: .pt(x: 10, y: 10, width: 180, height: 60)))]
        )
        let pdf = String(try PDFDrawing.render([page]).map { Character(UnicodeScalar($0)) })
        #expect(pdf.contains("/Subtype /CIDFontType2"))
        let face = try Self.compositeFace()
        let subsetLength = try #require(face.subsetTrueTypeData(usedGlyphIDs: [3])).count
        #expect(pdf.contains("/Length1 \(subsetLength)"))
        let prefixPattern = "/BaseFont /[A-Z]{6}\\+" + NSRegularExpression.escapedPattern(for: Self.psName)
        #expect(pdf.range(of: prefixPattern, options: .regularExpression) != nil)
    }

    // MARK: - TA_UPDATECP

    @Test func updateCurrentPositionAdvancesConsecutiveTextOutput() throws {
        let commands = try MetafileDecoder.decode(Self.makeUpdateCPWMF(), targetWidthPt: 100, targetHeightPt: 100)
        let texts = commands.compactMap { command -> (String, Double)? in
            if case let .text(string, x, _, _, _, _, _, _, _) = command { return (string, x) }
            return nil
        }
        #expect(texts.map(\.0) == ["AB", "CD", "EF"])
        let estimatedAB = MetafileBinary.estimatedTextWidth("AB", fontPt: 12)
        #expect(abs(texts[0].1 - 10) < 1e-6)
        #expect(abs(texts[1].1 - (10 + estimatedAB)) < 1e-6)
        #expect(abs(texts[2].1 - (10 + estimatedAB + 15)) < 1e-6, "dx array [7, 8] advances by 15")
    }

    private static func makeUpdateCPWMF() -> Data {
        var records: [UInt8] = []
        func u16(_ value: UInt16, into out: inout [UInt8]) { out += [UInt8(value & 0xFF), UInt8(value >> 8)] }
        func u32(_ value: UInt32, into out: inout [UInt8]) {
            u16(UInt16(value & 0xFFFF), into: &out)
            u16(UInt16(value >> 16), into: &out)
        }
        func record(_ function: UInt16, _ words: [UInt16], bytes: [UInt8] = []) {
            var payload: [UInt8] = []
            for word in words { u16(word, into: &payload) }
            payload += bytes
            u32(UInt32(3 + payload.count / 2), into: &records)
            u16(function, into: &records)
            records += payload
        }
        record(0x020C, [100, 100])                       // SetWindowExt
        record(0x012E, [0x0001])                         // SetTextAlign(TA_UPDATECP)
        record(0x0214, [10, 10])                         // MoveTo(y, x)
        record(0x0521, [2], bytes: Array("AB".utf8) + [0, 0, 0, 0]) // TextOut (ref point ignored)
        record(0x0A32, [0, 0, 2, 0], bytes: Array("CD".utf8) + [7, 0, 8, 0]) // ExtTextOut + dx
        record(0x0A32, [0, 0, 2, 0], bytes: Array("EF".utf8))
        record(0x0000, [])

        var header: [UInt8] = []
        u16(1, into: &header); u16(9, into: &header); u16(0x0300, into: &header)
        u32(UInt32(9 + records.count / 2), into: &header)
        u16(0, into: &header); u32(16, into: &header); u16(0, into: &header)
        return Data(header + records)
    }
}
