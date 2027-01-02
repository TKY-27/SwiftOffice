import Foundation
import SwiftOfficeCore

// MARK: - WinAnsi (Windows-1252) Encoder for Standard 14 Fonts

enum PDFWinAnsiEncoder {
    private static let extraMap: [UInt32: UInt8] = [
        0x20AC: 0x80, 0x201A: 0x82, 0x0192: 0x83, 0x201E: 0x84, 0x2026: 0x85,
        0x2020: 0x86, 0x2021: 0x87, 0x02C6: 0x88, 0x2030: 0x89, 0x0160: 0x8A,
        0x2039: 0x8B, 0x0152: 0x8C, 0x017D: 0x8E, 0x2018: 0x91, 0x2019: 0x92,
        0x201C: 0x93, 0x201D: 0x94, 0x2022: 0x95, 0x2013: 0x96, 0x2014: 0x97,
        0x02DC: 0x98, 0x2122: 0x99, 0x0161: 0x9A, 0x203A: 0x9B, 0x0153: 0x9C,
        0x017E: 0x9E, 0x0178: 0x9F
    ]

    static func winAnsiByte(for ch: Character) -> UInt8? {
        let scalars = ch.unicodeScalars
        guard scalars.count == 1, let first = scalars.first else { return nil }
        return winAnsiByte(scalar: first.value)
    }

    static func winAnsiByte(scalar v: UInt32) -> UInt8? {
        if v >= 0x20 && v <= 0x7E { return UInt8(v) }
        if v >= 0xA0 && v <= 0xFF { return UInt8(v) }
        return extraMap[v]
    }

    static func encodeLiteral(_ text: String) -> String {
        var copy = text
        let asciiEncoded: String? = copy.withUTF8 { buf in
            var out: [UInt8] = []
            out.reserveCapacity(buf.count + 4)
            out.append(0x28) // '('
            for i in 0..<buf.count {
                let b = buf[i]
                if b < 0x20 || b > 0x7E { return nil }
                if b == 0x28 || b == 0x29 || b == 0x5C { out.append(0x5C) }
                out.append(b)
            }
            out.append(0x29) // ')'
            return String(decoding: out, as: UTF8.self)
        }
        if let asciiEncoded { return asciiEncoded }

        var out: [UInt8] = [0x28]
        out.reserveCapacity(text.utf8.count + 8)
        for ch in text {
            let byte = winAnsiByte(for: ch) ?? 0x3F
            switch byte {
            case 0x28, 0x29, 0x5C:
                out.append(0x5C)
                out.append(byte)
            default:
                if byte >= 0x20 && byte <= 0x7E {
                    out.append(byte)
                } else {
                    out.append(0x5C)
                    out.append(0x30 + ((byte >> 6) & 7))
                    out.append(0x30 + ((byte >> 3) & 7))
                    out.append(0x30 + (byte & 7))
                }
            }
        }
        out.append(0x29)
        return String(decoding: out, as: UTF8.self)
    }
}

// MARK: - SFNT TrueType (`/CIDFontType2`) and OpenType CFF (`/CIDFontType0C`) PDF Font Embedder

enum PDFRunBackend: Equatable {
    case standard14(baseFont: String)
    case embeddedSFNT(fontKey: String, face: SFNTFontFace, syntheticBold: Bool, syntheticItalic: Bool)
    case cidFallbackCJK(syntheticBold: Bool, syntheticItalic: Bool)

    static func == (lhs: PDFRunBackend, rhs: PDFRunBackend) -> Bool {
        switch (lhs, rhs) {
        case (.standard14(let a), .standard14(let b)):
            return a == b
        case let (.embeddedSFNT(k1, _, b1, i1), .embeddedSFNT(k2, _, b2, i2)):
            return k1 == k2 && b1 == b2 && i1 == i2
        case let (.cidFallbackCJK(b1, i1), .cidFallbackCJK(b2, i2)):
            return b1 == b2 && i1 == i2
        default:
            return false
        }
    }
}

struct PDFEncodedGlyph: Sendable {
    let glyphID: UInt16
    let utf16Units: [UInt16]
    var fallbackWidth1000: Int = 1_000
    /// Where a shaped glyph stands.
    var placement: Placement?

    struct Placement: Sendable {
        /// Distance from the start of the chunk and above the baseline, in em.
        let x: Double
        let y: Double
        /// Group of glyphs that stand for `utf16Units` together, counted from the left.
        let cluster: Int
    }
}

struct PDFSegmentedChunk {
    var text: String
    var glyphs: [PDFEncodedGlyph]
    var backend: PDFRunBackend
    var advanceFactorSum: Double
    var characterCount: Int
    /// Horizontal scaling of a font that stands in for a narrower or wider one.
    var widthScale = 1.0
    /// What to copy and search for where it is not what is drawn, such as brackets that are mirrored.
    var actualText: String?
    /// Between letters that connect there is no room for extra spacing.
    var isCursive = false
    /// Letters that only stand nearer to each other or further apart than usual.
    var isKerned = false
}

package enum PDFFontEmbedder {
    @TaskLocal package static var disableSystemFontFallback = false
    /// Takes an embedded font also for text in Arial and others that every viewer has.
    @TaskLocal static var embedsAllFonts = false

    static func advanceFactor(for ch: Character, style: TextStyle, theme: Theme, usesMajor: Bool) -> Double {
        OfficeTextFont.resolve(style, theme: theme, usesMajor: usesMajor).advanceFactor(ch)
    }

    /// The glyphs of a span from left to right, in runs of one font. Their advances are the ones that lines were broken with.
    /// `kerns` also applies the pairs and ligatures of Latin, Greek and Cyrillic letters, inside of the width of each word.
    static func chunks(
        of text: String, context: TextContext, language: String?, font: OfficeTextFont, kerns: Bool = false
    ) -> [PDFSegmentedChunk] {
        func plain(_ text: String) -> [PDFSegmentedChunk] {
            kerns ? kernedChunks(of: text, language: language, font: font) : segmentText(text, font: font)
        }
        guard context.isRightToLeft || ShapingScript.isNeeded(in: text) else { return plain(text) }
        var result: [PDFSegmentedChunk] = []
        let pieces = font.pieces(of: Array(text), context: context, language: language)
        for piece in context.isRightToLeft ? pieces.reversed() : pieces {
            if let run = piece.run {
                result.append(shapedChunk(run, scalars: piece.scalars, font: font))
            } else if context.isRightToLeft {
                for character in piece.characters.reversed() {
                    let mirrored = String(String.UnicodeScalarView(character.unicodeScalars.map(UnicodeTextData.mirrored)))
                    var parts = segmentText(mirrored, font: font)
                    if mirrored != String(character) { for index in parts.indices { parts[index].actualText = String(character) } }
                    result += parts
                }
            } else {
                result += plain(String(piece.characters))
            }
        }
        return result
    }

    private static func kernedChunks(of text: String, language: String?, font: OfficeTextFont) -> [PDFSegmentedChunk] {
        // A font that is stretched to stand in for another one has other pairs than that one.
        guard let face = font.latinFace, font.latinWidthScale == 1 else { return segmentText(text, font: font) }
        let scalars = Array(text.precomposedStringWithCanonicalMapping.unicodeScalars)
        var result: [PDFSegmentedChunk] = []
        var (plainStart, index) = (0, 0)
        func addPlain(upTo end: Int) {
            guard plainStart < end else { return }
            result += segmentText(String(String.UnicodeScalarView(scalars[plainStart..<end])), font: font)
        }
        while index < scalars.count {
            let start = index
            var script: ShapingScript?
            while index < scalars.count, !scalars[index].properties.isWhitespace, !OfficeTextFont.isEastAsian(scalars[index].value),
                  face.glyphID(for: scalars[index].value) != nil, !OfficeFontRegistry.isZeroWidthIgnorable(scalars[index].value) {
                let own = ShapingScript(alphabetOf: scalars[index].value)
                if let own, let script, own != script { break }
                script = script ?? own
                index += 1
            }
            let word = Array(scalars[start..<index])
            if let script, let run = font.kernedWord(word, script: script, language: language) {
                addPlain(upTo: start)
                result.append(fitted(shapedChunk(run, scalars: word, font: font), word, font: font))
                plainStart = index
            }
            if index == start { index += 1 }
        }
        addPlain(upTo: scalars.count)
        return result
    }

    /// The word as wide as its letters are without pairs, which is how lines were broken.
    private static func fitted(
        _ chunk: PDFSegmentedChunk, _ scalars: [Unicode.Scalar], font: OfficeTextFont
    ) -> PDFSegmentedChunk {
        var chunk = chunk
        let width = scalars.reduce(0) { $0 + font.advanceFactor(Character($1)) }
        let gap = (width - chunk.advanceFactorSum) / Double(max(1, chunk.characterCount - 1))
        chunk.glyphs = chunk.glyphs.map { glyph in
            var glyph = glyph
            glyph.placement = glyph.placement.map { .init(x: $0.x + gap * Double($0.cluster), y: $0.y, cluster: $0.cluster) }
            return glyph
        }
        (chunk.advanceFactorSum, chunk.isKerned) = (width, true)
        return chunk
    }

    private static func shapedChunk(_ run: ShapedRun, scalars: [Unicode.Scalar], font: OfficeTextFont) -> PDFSegmentedChunk {
        let isSyntheticBold = font.isBold && !run.face.isBoldFace
        let unitsPerEm = Double(run.face.unitsPerEm)
        var chunk = PDFSegmentedChunk(
            text: String(String.UnicodeScalarView(scalars)), glyphs: [],
            backend: .embeddedSFNT(
                fontKey: run.fontKey, face: run.face, syntheticBold: isSyntheticBold,
                syntheticItalic: font.isItalic && !run.face.isItalicFace
            ),
            advanceFactorSum: 0, characterCount: 0
        )
        chunk.isCursive = run.isCursive
        var number = -1
        var last: Int?
        for glyph in run.word.glyphs {
            if glyph.cluster != last {
                // The room that imitated bold needs goes behind each cluster.
                if last != nil { chunk.advanceFactorSum += font.addedAdvance(in: run) }
                number += 1
                last = glyph.cluster
            }
            let units = Array(String(String.UnicodeScalarView(scalars[run.word.clusters[glyph.cluster]])).utf16)
            var encoded = PDFEncodedGlyph(glyphID: glyph.id, utf16Units: units)
            encoded.placement = .init(
                x: chunk.advanceFactorSum + Double(glyph.x) / unitsPerEm, y: Double(glyph.y) / unitsPerEm, cluster: number
            )
            chunk.glyphs.append(encoded)
            chunk.advanceFactorSum += Double(glyph.advance) / unitsPerEm
        }
        if last != nil { chunk.advanceFactorSum += font.addedAdvance(in: run) }
        chunk.characterCount = run.isCursive ? 0 : run.word.clusters.count
        return chunk
    }

    /// Splits text into runs of one PDF font, one glyph for every character.
    static func segmentText(_ rawText: String, font: OfficeTextFont) -> [PDFSegmentedChunk] {
        let scalars = Array(rawText.precomposedStringWithCanonicalMapping.unicodeScalars)
        var result: [PDFSegmentedChunk] = []
        var idx = 0
        while idx < scalars.count {
            let scalar = scalars[idx]
            let val = scalar.value
            idx += 1
            if val < 0x20 || OfficeFontRegistry.isZeroWidthIgnorable(val) {
                if val == 0x09 { appendSpace(advance: tabAdvance, font: font, into: &result) }
                continue
            }
            let next = idx < scalars.count ? scalars[idx] : nil
            let selector = next.flatMap { OfficeFontRegistry.isVariationSelector($0.value) ? $0 : nil }
            if let selector, let hit = font.resolveOther(val, variationSelector: selector.value) {
                appendGlyphHit(hit, scalar: scalar, variationSelector: selector, font: font, into: &result)
                idx += 1
                continue
            }
            if !OfficeTextFont.isEastAsian(val) {
                if let face = font.latinFace, let glyph = face.glyphID(for: val) {
                    let hit = OfficeFontRegistry.ResolvedGlyph(font: face, glyphID: glyph, fontKey: font.latinFontKey)
                    appendGlyphHit(hit, scalar: scalar, font: font, into: &result)
                    continue
                }
                if font.latinFace == nil || !font.embedsAllFonts, PDFWinAnsiEncoder.winAnsiByte(scalar: val) != nil {
                    let advance = font.latinAdvance(val)
                        ?? standard14AdvanceFactor(for: Character(scalar), baseFont: font.baseFont)
                    appendChunk(
                        text: scalar, glyph: nil, backend: .standard14(baseFont: font.baseFont),
                        advance: advance, widthScale: font.latinWidthScale, into: &result
                    )
                    continue
                }
            }
            if let hit = font.resolveOther(val) {
                appendGlyphHit(hit, scalar: scalar, font: font, into: &result)
                continue
            }
            appendFallbackScalar(scalar, variationSelector: selector, font: font, into: &result)
            if selector != nil { idx += 1 }
        }
        return result
    }

    /// Advance in em of a tab that no layout has replaced.
    private static let tabAdvance = 2.0

    private static func appendSpace(advance: Double, font: OfficeTextFont, into result: inout [PDFSegmentedChunk]) {
        if font.embedsAllFonts, let face = font.latinFace, let glyph = face.glyphID(for: 0x20), face.advanceWidth(for: glyph) > 0 {
            let space = Double(face.advanceWidth(for: glyph)) / Double(face.unitsPerEm)
            appendChunk(
                text: " ", glyph: PDFEncodedGlyph(glyphID: glyph, utf16Units: [0x20]),
                backend: .embeddedSFNT(fontKey: font.latinFontKey, face: face, syntheticBold: false, syntheticItalic: false),
                advance: advance, widthScale: advance / space, into: &result
            )
            return
        }
        let space = Standard14Metrics.advance(byte: 0x20, baseFont: font.baseFont)
        appendChunk(
            text: " ", glyph: nil, backend: .standard14(baseFont: font.baseFont),
            advance: advance, widthScale: advance / space, into: &result
        )
    }

    private static func appendFallbackScalar(
        _ scalar: UnicodeScalar,
        variationSelector: UnicodeScalar?,
        font: OfficeTextFont,
        into result: inout [PDFSegmentedChunk]
    ) {
        let adv = HeuristicTextMeasurer.characterWidthFactor(Character(scalar))
            + (font.isBold ? OfficeTextFont.syntheticBoldAdvance : 0.0)
        let glyph = PDFEncodedGlyph(
            glyphID: 0, utf16Units: utf16Units(scalar, variationSelector),
            fallbackWidth1000: max(250, min(2_000, Int((adv * 1000.0).rounded())))
        )
        appendChunk(
            text: scalar,
            glyph: glyph,
            backend: .cidFallbackCJK(syntheticBold: font.isBold, syntheticItalic: font.isItalic),
            advance: adv,
            into: &result
        )
    }

    private static func appendGlyphHit(
        _ hit: OfficeFontRegistry.ResolvedGlyph,
        scalar: UnicodeScalar,
        variationSelector: UnicodeScalar? = nil,
        font: OfficeTextFont,
        into result: inout [PDFSegmentedChunk]
    ) {
        let synBold = font.isBold && !hit.font.isBoldFace
        let scale = OfficeTextFont.isEastAsian(scalar.value) ? 1 : font.latinWidthScale
        let adv = Double(hit.font.advanceWidth(for: hit.glyphID)) / Double(hit.font.unitsPerEm) * scale
            + (synBold ? OfficeTextFont.syntheticBoldAdvance : 0.0)
        appendChunk(
            text: scalar,
            glyph: PDFEncodedGlyph(
                glyphID: hit.glyphID,
                utf16Units: utf16Units(scalar, variationSelector)
            ),
            backend: .embeddedSFNT(
                fontKey: hit.fontKey,
                face: hit.font,
                syntheticBold: synBold,
                syntheticItalic: font.isItalic && !hit.font.isItalicFace
            ),
            advance: adv,
            widthScale: scale,
            into: &result
        )
    }

    private static func utf16Units(_ scalar: UnicodeScalar, _ selector: UnicodeScalar?) -> [UInt16] {
        Array(String(scalar).utf16) + (selector.map { Array(String($0).utf16) } ?? [])
    }

    private static func appendChunk(
        text: UnicodeScalar,
        glyph: PDFEncodedGlyph?,
        backend: PDFRunBackend,
        advance: Double,
        widthScale: Double = 1,
        into result: inout [PDFSegmentedChunk]
    ) {
        if let lastIdx = result.indices.last, result[lastIdx].backend == backend, result[lastIdx].widthScale == widthScale {
            result[lastIdx].text.unicodeScalars.append(text)
            if let glyph { result[lastIdx].glyphs.append(glyph) }
            result[lastIdx].advanceFactorSum += advance
            result[lastIdx].characterCount += 1
        } else {
            result.append(PDFSegmentedChunk(
                text: String(text),
                glyphs: glyph.map { [$0] } ?? [],
                backend: backend,
                advanceFactorSum: advance,
                characterCount: 1,
                widthScale: widthScale
            ))
        }
    }
}

// MARK: - Materializing `/Type0` (`/CIDFontType2` TrueType and `/CIDFontType0C` OpenType CFF)

extension PDFFontEmbedder {
    /// Returns whether the file now has the font, and not rectangles in its place.
    static func populateEmbeddedFontObject(
        face: SFNTFontFace,
        type0ObjectID: Int,
        usedCodes: [UInt16: PDFGlyphUsageKey],
        subsetTags: inout Set<String>,
        store: inout PDFObjectStore
    ) -> Bool {
        let cleanPS = sanitizePDFName(face.postScriptName)
        let scale = 1000.0 / Double(max(1, face.unitsPerEm))
        let bbox = "[\(Int((Double(face.bbox.xMin) * scale).rounded())) "
            + "\(Int((Double(face.bbox.yMin) * scale).rounded())) "
            + "\(Int((Double(face.bbox.xMax) * scale).rounded())) "
            + "\(Int((Double(face.bbox.yMax) * scale).rounded()))]"
        let ascent = Int((Double(face.ascent) * scale).rounded())
        let descent = min(-1, Int((Double(face.descent) * scale).rounded()))
        let capH = Int((Double(face.capHeight) * scale).rounded())
        let flags = face.isFixedPitch ? 33 : 32

        let sortedCodes = usedCodes.keys.sorted()
        let orderedGIDs = sortedCodes.map { usedCodes[$0]?.glyphID ?? 0 }
        func subsetName() -> String {
            let tag = deterministicSubsetPrefix(
                name: cleanPS, identityKey: OfficeFontRegistry.faceIdentityKey(face), glyphIDs: orderedGIDs, used: &subsetTags
            )
            return "\(tag)+\(cleanPS)"
        }
        let wEntries = sortedCodes.compactMap { code -> String? in
            guard let entry = usedCodes[code] else { return nil }
            return "\(code) [\(face.scaledWidth1000(for: entry.glyphID))]"
        }
        let widthsArray = "/W [ \(wEntries.joined(separator: " ")) ]"

        let cidID: Int
        let effectiveFontName: String
        if face.hasCFF && !face.hasTrueTypeOutlines,
           let (cffBytes, isSubsetCFF): (Data, Bool) = face.subsetCFFData(glyphs: orderedGIDs, cids: sortedCodes)
               .map({ ($0, true) })
               ?? face.cidKeyedCFFData().map({ ($0, false) }) {
            effectiveFontName = isSubsetCFF ? subsetName() : cleanPS
            cidID = buildCFFCIDFontObject(
                cffBytes: cffBytes,
                ros: isSubsetCFF ? nil : face.cffROS,
                fontName: effectiveFontName,
                flags: flags,
                bbox: bbox,
                italicAngle: face.italicAngle,
                ascent: ascent,
                descent: descent,
                capH: capH,
                widthsArray: widthsArray,
                store: &store
            )
        } else if let subsetBytes = face.subsetTrueTypeData(usedGlyphIDs: Set(orderedGIDs)) {
            effectiveFontName = subsetName()
            cidID = buildTrueTypeCIDFontObject(
                sfntBytes: subsetBytes,
                fontName: effectiveFontName,
                flags: flags,
                bbox: bbox,
                italicAngle: face.italicAngle,
                ascent: ascent,
                descent: descent,
                capH: capH,
                widthsArray: widthsArray,
                usedCodes: usedCodes,
                maxCode: sortedCodes.last ?? 0,
                store: &store
            )
        } else if let fullBytes = face.standaloneTrueTypeData() {
            effectiveFontName = cleanPS
            cidID = buildTrueTypeCIDFontObject(
                sfntBytes: fullBytes,
                fontName: effectiveFontName,
                flags: flags,
                bbox: bbox,
                italicAngle: face.italicAngle,
                ascent: ascent,
                descent: descent,
                capH: capH,
                widthsArray: widthsArray,
                usedCodes: usedCodes,
                maxCode: sortedCodes.last ?? 0,
                store: &store
            )
        } else {
            let fallbackEntries = usedCodes.mapValues {
                PDFFallbackGlyphEntry(utf16Units: $0.utf16Units, width1000: 1_000)
            }
            populateSyntheticFallbackFontObject(
                type0ObjectID: type0ObjectID, entriesByCode: fallbackEntries, store: &store
            )
            return false
        }

        populateType0Font(
            type0ObjectID, name: effectiveFontName, cidID: cidID, utf16ByCode: usedCodes.mapValues(\.utf16Units), store: &store
        )
        return true
    }

    private static func populateType0Font(
        _ type0ObjectID: Int, name: String, cidID: Int, utf16ByCode: [UInt16: [UInt16]], store: inout PDFObjectStore
    ) {
        let cmapText = buildToUnicodeCMap(utf16ByCode: utf16ByCode, usesRanges: store.isVersion17)
        let (cmapStream, cmapFilter) = compressStream(Data(cmapText.utf8))
        let toUnicodeID = store.addObject(
            "<< \(cmapFilter)/Length \(cmapStream.count) >>",
            stream: cmapStream
        )

        store.setObject(
            type0ObjectID,
            body: "<< /Type /Font /Subtype /Type0 /BaseFont /\(name) "
                + "/Encoding /Identity-H /DescendantFonts [ \(cidID) 0 R ] "
                + "/ToUnicode \(toUnicodeID) 0 R >>"
        )
    }

    private static func buildCFFCIDFontObject(
        cffBytes: Data,
        ros: (registry: String, ordering: String, supplement: Int)?,
        fontName: String,
        flags: Int,
        bbox: String,
        italicAngle: Double,
        ascent: Int,
        descent: Int,
        capH: Int,
        widthsArray: String,
        store: inout PDFObjectStore
    ) -> Int {
        let (compressed, filter) = compressStream(cffBytes)
        let ff3ID = store.addObject(
            "<< /Subtype /CIDFontType0C \(filter)/Length \(compressed.count) >>",
            stream: compressed
        )
        let fdID = store.addObject(
            "<< /Type /FontDescriptor /FontName /\(fontName) /Flags \(flags) "
                + "/FontBBox \(bbox) /ItalicAngle \(PDFNum.fmt(italicAngle)) "
                + "/Ascent \(ascent) /Descent \(descent) /CapHeight \(capH) /StemV 80 "
                + "/FontFile3 \(ff3ID) 0 R >>"
        )
        let registry = PDFNum.escapeLiteralString(ros?.registry ?? "Adobe")
        let ordering = PDFNum.escapeLiteralString(ros?.ordering ?? "Identity")
        return store.addObject(
            "<< /Type /Font /Subtype /CIDFontType0 /BaseFont /\(fontName) "
                + "/CIDSystemInfo << /Registry \(registry) /Ordering \(ordering) /Supplement \(ros?.supplement ?? 0) >> "
                + "/FontDescriptor \(fdID) 0 R /DW 1000 \(widthsArray) >>"
        )
    }

    private static func buildTrueTypeCIDFontObject(
        sfntBytes: Data,
        fontName: String,
        flags: Int,
        bbox: String,
        italicAngle: Double,
        ascent: Int,
        descent: Int,
        capH: Int,
        widthsArray: String,
        usedCodes: [UInt16: PDFGlyphUsageKey],
        maxCode: UInt16,
        store: inout PDFObjectStore
    ) -> Int {
        let (compressed, filter) = compressStream(sfntBytes)
        let ff2ID = store.addObject(
            "<< \(filter)/Length \(compressed.count) /Length1 \(sfntBytes.count) >>",
            stream: compressed
        )
        let fdID = store.addObject(
            "<< /Type /FontDescriptor /FontName /\(fontName) /Flags \(flags) "
                + "/FontBBox \(bbox) /ItalicAngle \(PDFNum.fmt(italicAngle)) "
                + "/Ascent \(ascent) /Descent \(descent) /CapHeight \(capH) /StemV 80 "
                + "/FontFile2 \(ff2ID) 0 R >>"
        )
        let cidMapRaw = buildCIDToGIDMapData(usedCodes: usedCodes, maxCode: maxCode)
        let (cidMapStream, cidMapFilter) = compressStream(cidMapRaw)
        let cidMapID = store.addObject(
            "<< \(cidMapFilter)/Length \(cidMapStream.count) >>",
            stream: cidMapStream
        )
        return store.addObject(
            "<< /Type /Font /Subtype /CIDFontType2 /BaseFont /\(fontName) "
                + "/CIDSystemInfo << /Registry (Adobe) /Ordering (Identity) /Supplement 0 >> "
                + "/FontDescriptor \(fdID) 0 R /DW 1000 \(widthsArray) /CIDToGIDMap \(cidMapID) 0 R >>"
        )
    }

    /// ISO 32000-1 §9.6.4 deterministic 6-uppercase-letter subset tag (`ABCDEF+PostScriptName`).
    static func deterministicSubsetPrefix(
        name: String, identityKey: String, glyphIDs: [UInt16], used: inout Set<String>
    ) -> String {
        var hash: UInt64 = 0xCBF2_9CE4_8422_2325
        for byte in "\(name)\0\(identityKey)".utf8 {
            hash ^= UInt64(byte)
            hash &*= 0x0000_0100_0000_01B3
        }
        for gid in Set(glyphIDs).sorted() {
            hash ^= UInt64(gid & 0xFF)
            hash &*= 0x0000_0100_0000_01B3
            hash ^= UInt64(gid >> 8)
            hash &*= 0x0000_0100_0000_01B3
        }
        while true {
            var rem = hash
            var tag = ""
            for _ in 0..<6 {
                tag.append(Character(UnicodeScalar(UInt8(ascii: "A") + UInt8(rem % 26))))
                rem /= 26
            }
            if used.insert(tag).inserted { return tag }
            hash &+= 1
        }
    }

    static func populateSyntheticFallbackFontObject(
        type0ObjectID: Int,
        entriesByCode: [UInt16: PDFFallbackGlyphEntry],
        store: inout PDFObjectStore
    ) {
        let baseName = "SwiftOfficeFallback"
        let sfntBytes = PDFSyntheticFallbackFont.buildTrueTypeData(entriesByCode: entriesByCode)
        let (compressed, filter) = compressStream(sfntBytes)
        let ff2ID = store.addObject(
            "<< \(filter)/Length \(compressed.count) /Length1 \(sfntBytes.count) >>",
            stream: compressed
        )
        let fdID = store.addObject(
            "<< /Type /FontDescriptor /FontName /\(baseName) /Flags 32 "
                + "/FontBBox [0 -200 1000 880] /ItalicAngle 0 "
                + "/Ascent 880 /Descent -120 /CapHeight 740 /StemV 80 "
                + "/FontFile2 \(ff2ID) 0 R >>"
        )
        let sortedCodes = entriesByCode.keys.sorted()
        let wEntries = sortedCodes.compactMap { code -> String? in
            guard let entry = entriesByCode[code] else { return nil }
            return "\(code) [\(entry.width1000)]"
        }
        let widths = wEntries.isEmpty ? "" : " /W [ \(wEntries.joined(separator: " ")) ]"
        let cidID = store.addObject(
            "<< /Type /Font /Subtype /CIDFontType2 /BaseFont /\(baseName) "
                + "/CIDSystemInfo << /Registry (Adobe) /Ordering (Identity) /Supplement 0 >> "
                + "/FontDescriptor \(fdID) 0 R /DW 1000\(widths) /CIDToGIDMap /Identity >>"
        )
        populateType0Font(
            type0ObjectID, name: baseName, cidID: cidID, utf16ByCode: entriesByCode.mapValues(\.utf16Units), store: &store
        )
    }

    private static func buildCIDToGIDMapData(
        usedCodes: [UInt16: PDFGlyphUsageKey], maxCode: UInt16
    ) -> Data {
        let total = Int(maxCode) + 1
        var out = Data(count: total * 2)
        for (code, usage) in usedCodes where Int(code) < total {
            let idx = Int(code) * 2
            out[idx] = UInt8((usage.glyphID >> 8) & 0xFF)
            out[idx + 1] = UInt8(usage.glyphID & 0xFF)
        }
        return out
    }

    private static func compressStream(_ raw: Data) -> (Data, String) {
        if let z = try? Compression.zlibCompress(raw) {
            return (z, "/Filter /FlateDecode ")
        }
        return (raw, "")
    }

    /// Codes that follow each other and stand for characters that do too. A range may not change the high byte.
    private static func ranges(in utf16ByCode: [UInt16: [UInt16]]) -> [(codes: ClosedRange<UInt16>, unit: UInt16)] {
        var result: [(codes: ClosedRange<UInt16>, unit: UInt16)] = []
        for (code, units) in utf16ByCode.sorted(by: { $0.key < $1.key }) where units.count == 1 && code < 0xFFFF {
            if let last = result.last, last.codes.upperBound + 1 == code, code & 0xFF != 0,
               Int(last.unit) + last.codes.count == Int(units[0]), units[0] & 0xFF != 0 {
                result[result.count - 1].codes = last.codes.lowerBound...code
            } else {
                result.append((code...code, units[0]))
            }
        }
        return result.filter { $0.codes.count > 1 }
    }

    static func buildToUnicodeCMap(utf16ByCode: [UInt16: [UInt16]], usesRanges: Bool) -> String {
        let ranges = usesRanges ? ranges(in: utf16ByCode) : []
        let covered = Set(ranges.flatMap(\.codes))
        let sorted = utf16ByCode.keys.filter { !covered.contains($0) }.sorted()
        var lines: [String] = [
            "/CIDInit /ProcSet findresource begin",
            "12 dict begin",
            "begincmap",
            "/CIDSystemInfo << /Registry (Adobe) /Ordering (UCS) /Supplement 0 >> def",
            "/CMapName /Adobe-Identity-UCS def",
            "/CMapType 2 def",
            "1 begincodespacerange",
            "<0000> <FFFF>",
            "endcodespacerange"
        ]

        for start in stride(from: 0, to: ranges.count, by: 100) {
            let chunk = ranges[start..<min(start + 100, ranges.count)]
            lines.append("\(chunk.count) beginbfrange")
            for range in chunk {
                lines.append(String(format: "<%04X> <%04X> <%04X>", range.codes.lowerBound, range.codes.upperBound, range.unit))
            }
            lines.append("endbfrange")
        }

        var idx = 0
        while idx < sorted.count {
            let chunkEnd = min(idx + 100, sorted.count)
            lines.append("\(chunkEnd - idx) beginbfchar")
            for k in idx..<chunkEnd {
                let code = sorted[k]
                let units = utf16ByCode[code] ?? [0xFFFD]
                let dstHex = units.map { String(format: "%04X", $0) }.joined()
                lines.append(String(format: "<%04X> <%@>", code, dstHex))
            }
            lines.append("endbfchar")
            idx = chunkEnd
        }

        lines.append(contentsOf: [
            "endcmap",
            "CMapName currentdict /CMap defineresource pop",
            "end",
            "end"
        ])
        return lines.joined(separator: "\n") + "\n"
    }

    private static func sanitizePDFName(_ raw: String) -> String {
        let filtered = raw.filter {
            $0.isASCII && !$0.isWhitespace && !"()<>[]{}/%#".contains($0)
        }
        // Names in PDF have up to 127 bytes, with the mark of a subset.
        return filtered.isEmpty ? "EmbeddedOfficeFont" : String(filtered.prefix(120))
    }

    static func standard14AdvanceFactor(for ch: Character, baseFont: String) -> Double {
        PDFWinAnsiEncoder.winAnsiByte(for: ch).map { Standard14Metrics.advance(byte: $0, baseFont: baseFont) } ?? 0.556
    }
}
