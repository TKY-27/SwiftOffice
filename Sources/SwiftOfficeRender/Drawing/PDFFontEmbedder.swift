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
        var out = "("
        for ch in text {
            let byte = winAnsiByte(for: ch) ?? 0x3F
            switch byte {
            case 0x28: out += "\\("
            case 0x29: out += "\\)"
            case 0x5C: out += "\\\\"
            default:
                if byte >= 0x20 && byte <= 0x7E {
                    out.append(Character(UnicodeScalar(byte)))
                } else {
                    out += String(format: "\\%03o", byte)
                }
            }
        }
        out += ")"
        return out
    }
}

// MARK: - Unified SFNT TrueType (`/CIDFontType2`) & OpenType CFF (`/CIDFontType0C`) PDF Font Embedder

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
    let pdfCode: UInt16
    let glyphID: UInt16
    let utf16Units: [UInt16]
    var fallbackWidth1000: Int = 1_000
}

struct PDFSegmentedChunk {
    var text: String
    var glyphs: [PDFEncodedGlyph]
    var backend: PDFRunBackend
    var advanceFactorSum: Double
    var characterCount: Int
}

package enum PDFFontEmbedder {
    @TaskLocal package static var disableSystemFontFallback = false

    static func advanceFactor(
        for ch: Character,
        style: TextStyle,
        theme: Theme,
        usesMajor: Bool
    ) -> Double {
        let nfc = String(ch).precomposedStringWithCanonicalMapping
        let scalars = Array(nfc.unicodeScalars)
        guard !scalars.isEmpty else { return 0.0 }
        if scalars.allSatisfy({ OfficeFontRegistry.isZeroWidthIgnorable($0.value) }) {
            return 0.0
        }

        let wantBold = style.isBold == true
        let wantItalic = style.isItalic == true
        let isEA = scalars.contains { isEastAsianScalar($0.value) }
        let requested = resolveRequestedFamily(isEA: isEA, style: style, theme: theme, usesMajor: usesMajor)

        if let custom = OfficeFontRegistry.shared.resolveCustomFont(
            family: requested, bold: wantBold, italic: wantItalic
        ), let first = scalars.first {
            let uvs = (scalars.count >= 2 && OfficeFontRegistry.isVariationSelector(scalars[1].value))
                ? scalars[1].value : nil
            let gid = uvs.flatMap { custom.glyphID(for: first.value, variationSelector: $0) }
                ?? custom.glyphID(for: first.value)
            if let gid {
                let syn = (wantBold && !custom.isBoldFace) ? 0.035 : 0.0
                return Double(custom.advanceWidth(for: gid)) / Double(custom.unitsPerEm) + syn
            }
        }

        if !isEA, scalars.count == 1, PDFWinAnsiEncoder.winAnsiByte(scalar: scalars[0].value) != nil {
            let base = standard14BaseFont(for: requested, bold: wantBold, italic: wantItalic)
            return standard14AdvanceFactor(for: Character(scalars[0]), baseFont: base)
        }

        if disableSystemFontFallback {
            return HeuristicTextMeasurer.characterWidthFactor(ch)
        }

        let primary = OfficeFontRegistry.shared.resolveFont(family: requested, bold: wantBold, italic: wantItalic)
        let tokens = OfficeFontRegistry.shared.shapeText(nfc, primary: primary, bold: wantBold, italic: wantItalic)
        var sum = 0.0
        for tok in tokens {
            switch tok {
            case .newline:
                break
            case .tab:
                sum += 2.0
            case .resolved(_, let hit):
                let syn = (wantBold && !hit.font.isBoldFace) ? 0.035 : 0.0
                sum += Double(hit.font.advanceWidth(for: hit.glyphID)) / Double(hit.font.unitsPerEm) + syn
            case .fallbackScalar(let v):
                sum += UnicodeScalar(v).map { HeuristicTextMeasurer.characterWidthFactor(Character($0)) } ?? 0.6
            }
        }
        return sum
    }

    static func segmentText(
        _ rawText: String,
        style: TextStyle,
        theme: Theme,
        usesMajor: Bool
    ) -> [PDFSegmentedChunk] {
        guard !rawText.isEmpty else { return [] }
        let nfc = rawText.precomposedStringWithCanonicalMapping
        let scalars = Array(nfc.unicodeScalars)
        var result: [PDFSegmentedChunk] = []

        let wantBold = style.isBold == true
        let wantItalic = style.isItalic == true
        let eaFamily = resolveRequestedFamily(isEA: true, style: style, theme: theme, usesMajor: usesMajor)
        let latFamily = resolveRequestedFamily(isEA: false, style: style, theme: theme, usesMajor: usesMajor)
        let customEA = OfficeFontRegistry.shared.resolveCustomFont(family: eaFamily, bold: wantBold, italic: wantItalic)
        let customLat = OfficeFontRegistry.shared.resolveCustomFont(family: latFamily, bold: wantBold, italic: wantItalic)

        var idx = 0
        while idx < scalars.count {
            let val = scalars[idx].value
            if val == 0x0D || OfficeFontRegistry.isZeroWidthIgnorable(val) {
                idx += 1
                continue
            }

            let isEA = isEastAsianScalar(val)
            let reqFamily = isEA ? eaFamily : latFamily
            let customFace = isEA ? customEA : customLat

            if !disableSystemFontFallback,
               idx + 1 < scalars.count, OfficeFontRegistry.isVariationSelector(scalars[idx + 1].value) {
                let vsVal = scalars[idx + 1].value
                let primary = customFace ?? OfficeFontRegistry.shared.resolveFont(
                    family: reqFamily, bold: wantBold, italic: wantItalic
                )
                if let uvsHit = OfficeFontRegistry.shared.resolveUVSGlyph(
                    primary: primary, baseScalar: val, variationSelector: vsVal, bold: wantBold, italic: wantItalic
                ) {
                    appendGlyphHit(
                        uvsHit, baseScalar: val, variationSelector: vsVal,
                        wantBold: wantBold, wantItalic: wantItalic, into: &result
                    )
                    idx += 2
                    continue
                }
            }

            if let cf = customFace, let gid = cf.glyphID(for: val) {
                let fKey = "pdf-\(cf.postScriptName)-\(cf.isBoldFace ? 1 : 0)\(cf.isItalicFace ? 1 : 0)-\(cf.numGlyphs)"
                let hit = OfficeFontRegistry.ResolvedGlyph(font: cf, glyphID: gid, fontKey: fKey)
                appendGlyphHit(hit, baseScalar: val, wantBold: wantBold, wantItalic: wantItalic, into: &result)
                idx += 1
                continue
            }

            if !isEA, PDFWinAnsiEncoder.winAnsiByte(scalar: val) != nil, let us = UnicodeScalar(val) {
                let ch = Character(us)
                let baseFont = standard14BaseFont(for: reqFamily, bold: wantBold, italic: wantItalic)
                let adv = standard14AdvanceFactor(for: ch, baseFont: baseFont)
                appendChunk(
                    text: String(ch), glyph: nil,
                    backend: .standard14(baseFont: baseFont), advance: adv, into: &result
                )
                idx += 1
                continue
            }

            if !disableSystemFontFallback {
                let primary = OfficeFontRegistry.shared.resolveFont(
                    family: reqFamily, bold: wantBold, italic: wantItalic
                )
                if let hit = OfficeFontRegistry.shared.resolveGlyph(
                    primary: primary, scalar: val, bold: wantBold, italic: wantItalic
                ) {
                    appendGlyphHit(hit, baseScalar: val, wantBold: wantBold, wantItalic: wantItalic, into: &result)
                    idx += 1
                    continue
                }
            }

            let trailingVS: UInt32? = (idx + 1 < scalars.count
                && OfficeFontRegistry.isVariationSelector(scalars[idx + 1].value))
                ? scalars[idx + 1].value : nil
            appendFallbackScalar(
                val, variationSelector: trailingVS,
                wantBold: wantBold, wantItalic: wantItalic, into: &result
            )
            idx += (trailingVS != nil) ? 2 : 1
        }
        return result
    }

    private static func appendFallbackScalar(
        _ baseScalar: UInt32,
        variationSelector: UInt32?,
        wantBold: Bool,
        wantItalic: Bool,
        into result: inout [PDFSegmentedChunk]
    ) {
        guard let us = UnicodeScalar(baseScalar) else { return }
        var str = String(us)
        if let vs = variationSelector, let vsScalar = UnicodeScalar(vs) {
            str.append(Character(vsScalar))
        }
        let adv = HeuristicTextMeasurer.characterWidthFactor(Character(us)) + (wantBold ? 0.035 : 0.0)
        let w1000 = max(250, min(2_000, Int((adv * 1000.0).rounded())))
        let glyph = PDFEncodedGlyph(
            pdfCode: 0, glyphID: 0, utf16Units: Array(str.utf16), fallbackWidth1000: w1000
        )
        appendChunk(
            text: str,
            glyph: glyph,
            backend: .cidFallbackCJK(syntheticBold: wantBold, syntheticItalic: wantItalic),
            advance: adv,
            into: &result
        )
    }

    private static func appendGlyphHit(
        _ hit: OfficeFontRegistry.ResolvedGlyph,
        baseScalar: UInt32,
        variationSelector: UInt32? = nil,
        wantBold: Bool,
        wantItalic: Bool,
        into result: inout [PDFSegmentedChunk]
    ) {
        guard let us = UnicodeScalar(baseScalar) else { return }
        var str = String(us)
        if let vs = variationSelector, let vsScalar = UnicodeScalar(vs) {
            str.append(Character(vsScalar))
        }
        let utf16 = Array(str.utf16)
        let code = hit.font.pdfCharacterCode(for: hit.glyphID)
        let synBold = wantBold && !hit.font.isBoldFace
        let synItalic = wantItalic && !hit.font.isItalicFace
        let adv = Double(hit.font.advanceWidth(for: hit.glyphID)) / Double(hit.font.unitsPerEm)
            + (synBold ? 0.035 : 0.0)
        let glyph = PDFEncodedGlyph(pdfCode: code, glyphID: hit.glyphID, utf16Units: utf16)
        appendChunk(
            text: str,
            glyph: glyph,
            backend: .embeddedSFNT(
                fontKey: hit.fontKey,
                face: hit.font,
                syntheticBold: synBold,
                syntheticItalic: synItalic
            ),
            advance: adv,
            into: &result
        )
    }

    private static func appendChunk(
        text: String,
        glyph: PDFEncodedGlyph?,
        backend: PDFRunBackend,
        advance: Double,
        into result: inout [PDFSegmentedChunk]
    ) {
        if let lastIdx = result.indices.last, result[lastIdx].backend == backend {
            result[lastIdx].text += text
            if let glyph { result[lastIdx].glyphs.append(glyph) }
            result[lastIdx].advanceFactorSum += advance
            result[lastIdx].characterCount += 1
        } else {
            result.append(PDFSegmentedChunk(
                text: text,
                glyphs: glyph.map { [$0] } ?? [],
                backend: backend,
                advanceFactorSum: advance,
                characterCount: 1
            ))
        }
    }
}

// MARK: - Materializing `/Type0` (`/CIDFontType2` TrueType & `/CIDFontType0C` OpenType CFF)

extension PDFFontEmbedder {
    static func populateEmbeddedFontObject(
        face: SFNTFontFace,
        type0ObjectID: Int,
        usedCodes: [UInt16: PDFGlyphUsageKey],
        store: inout PDFObjectStore
    ) {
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
        let wEntries = sortedCodes.compactMap { code -> String? in
            guard let entry = usedCodes[code] else { return nil }
            return "\(code) [\(face.scaledWidth1000(for: entry.glyphID))]"
        }
        let widthsArray = "/W [ \(wEntries.joined(separator: " ")) ]"

        let cidID: Int
        if face.hasCFF && !face.hasTrueTypeOutlines,
           let cffBytes = face.subsetCIDKeyedCFFData(orderedOriginalGIDs: orderedGIDs) {
            let (compressed, filter) = compressStream(cffBytes)
            let ff3ID = store.addObject(
                "<< /Subtype /CIDFontType0C \(filter)/Length \(compressed.count) >>",
                stream: compressed
            )
            let fdID = store.addObject(
                "<< /Type /FontDescriptor /FontName /\(cleanPS) /Flags \(flags) "
                    + "/FontBBox \(bbox) /ItalicAngle \(PDFNum.fmt(face.italicAngle)) "
                    + "/Ascent \(ascent) /Descent \(descent) /CapHeight \(capH) /StemV 80 "
                    + "/FontFile3 \(ff3ID) 0 R >>"
            )
            cidID = store.addObject(
                "<< /Type /Font /Subtype /CIDFontType0 /BaseFont /\(cleanPS) "
                    + "/CIDSystemInfo << /Registry (Adobe) /Ordering (Identity) /Supplement 0 >> "
                    + "/FontDescriptor \(fdID) 0 R /DW 1000 \(widthsArray) >>"
            )
        } else if let sfntBytes = face.standaloneTrueTypeData() {
            let (compressed, filter) = compressStream(sfntBytes)
            let ff2ID = store.addObject(
                "<< \(filter)/Length \(compressed.count) /Length1 \(sfntBytes.count) >>",
                stream: compressed
            )
            let fdID = store.addObject(
                "<< /Type /FontDescriptor /FontName /\(cleanPS) /Flags \(flags) "
                    + "/FontBBox \(bbox) /ItalicAngle \(PDFNum.fmt(face.italicAngle)) "
                    + "/Ascent \(ascent) /Descent \(descent) /CapHeight \(capH) /StemV 80 "
                    + "/FontFile2 \(ff2ID) 0 R >>"
            )
            let cidMapRaw = buildCIDToGIDMapData(usedCodes: usedCodes, maxCode: sortedCodes.last ?? 0)
            let (cidMapStream, cidMapFilter) = compressStream(cidMapRaw)
            let cidMapID = store.addObject(
                "<< \(cidMapFilter)/Length \(cidMapStream.count) >>",
                stream: cidMapStream
            )
            cidID = store.addObject(
                "<< /Type /Font /Subtype /CIDFontType2 /BaseFont /\(cleanPS) "
                    + "/CIDSystemInfo << /Registry (Adobe) /Ordering (Identity) /Supplement 0 >> "
                    + "/FontDescriptor \(fdID) 0 R /DW 1000 \(widthsArray) /CIDToGIDMap \(cidMapID) 0 R >>"
            )
        } else {
            let fallbackEntries = usedCodes.mapValues {
                PDFFallbackGlyphEntry(utf16Units: $0.utf16Units, width1000: 1_000)
            }
            populateSyntheticFallbackFontObject(
                type0ObjectID: type0ObjectID, entriesByCode: fallbackEntries, store: &store
            )
            return
        }

        let utf16Map = usedCodes.mapValues(\.utf16Units)
        let cmapText = buildToUnicodeCMap(utf16ByCode: utf16Map)
        let (cmapStream, cmapFilter) = compressStream(Data(cmapText.utf8))
        let toUnicodeID = store.addObject(
            "<< \(cmapFilter)/Length \(cmapStream.count) >>",
            stream: cmapStream
        )

        store.setObject(
            type0ObjectID,
            body: "<< /Type /Font /Subtype /Type0 /BaseFont /\(cleanPS) "
                + "/Encoding /Identity-H /DescendantFonts [ \(cidID) 0 R ] "
                + "/ToUnicode \(toUnicodeID) 0 R >>"
        )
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
        let cmapText = buildToUnicodeCMap(utf16ByCode: entriesByCode.mapValues(\.utf16Units))
        let (cmapStream, cmapFilter) = compressStream(Data(cmapText.utf8))
        let toUnicodeID = store.addObject(
            "<< \(cmapFilter)/Length \(cmapStream.count) >>",
            stream: cmapStream
        )
        store.setObject(
            type0ObjectID,
            body: "<< /Type /Font /Subtype /Type0 /BaseFont /\(baseName) "
                + "/Encoding /Identity-H /DescendantFonts [ \(cidID) 0 R ] "
                + "/ToUnicode \(toUnicodeID) 0 R >>"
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

    private static func buildToUnicodeCMap(utf16ByCode: [UInt16: [UInt16]]) -> String {
        let sorted = utf16ByCode.keys.sorted()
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

    // MARK: - Standard 14 Official AFM Metrics & Script Helpers

    private static func resolveRequestedFamily(
        isEA: Bool,
        style: TextStyle,
        theme: Theme,
        usesMajor: Bool
    ) -> String {
        let set = usesMajor ? theme.fonts.major : theme.fonts.minor
        let themeEA = theme.fonts.resolvedEastAsian(major: usesMajor, language: style.language)
        let raw = isEA
            ? (style.fonts.eastAsian ?? themeEA ?? style.fonts.latin ?? set.latin ?? "Noto Sans CJK JP")
            : (style.fonts.latin ?? set.latin ?? "Helvetica")
        if let resolved = theme.fonts.resolveTypefaceToken(raw, language: style.language) {
            return resolved
        }
        return isEA ? (themeEA ?? "Noto Sans CJK JP") : "Helvetica"
    }

    private static func sanitizePDFName(_ raw: String) -> String {
        let filtered = raw.filter {
            $0.isASCII && !$0.isWhitespace && !"()<>[]{}/%#".contains($0)
        }
        return filtered.isEmpty ? "EmbeddedOfficeFont" : filtered
    }

    private static func isEastAsianScalar(_ v: UInt32) -> Bool {
        (0x1100...0x11FF).contains(v)
            || (0x2E80...0x9FFF).contains(v)
            || (0xAC00...0xD7FF).contains(v)
            || (0xF900...0xFAFF).contains(v)
            || (0xFE10...0xFE6F).contains(v)
            || (0xFF00...0xFFEF).contains(v)
            || (0x20000...0x323AF).contains(v)
    }

    private static func standard14BaseFont(for requested: String, bold: Bool, italic: Bool) -> String {
        let norm = requested.lowercased().filter { $0.isLetter || $0.isNumber }
        if isMonoFamily(norm) {
            return selectFontVariant(
                regular: "Courier", bold: "Courier-Bold",
                italic: "Courier-Oblique", boldItalic: "Courier-BoldOblique",
                isBold: bold, isItalic: italic
            )
        }
        if isSerifFamily(norm) {
            return selectFontVariant(
                regular: "Times-Roman", bold: "Times-Bold",
                italic: "Times-Italic", boldItalic: "Times-BoldItalic",
                isBold: bold, isItalic: italic
            )
        }
        return selectFontVariant(
            regular: "Helvetica", bold: "Helvetica-Bold",
            italic: "Helvetica-Oblique", boldItalic: "Helvetica-BoldOblique",
            isBold: bold, isItalic: italic
        )
    }

    private static func isMonoFamily(_ norm: String) -> Bool {
        ["mono", "courier", "consolas", "menlo", "cascadia"].contains { norm.contains($0) }
    }

    private static func isSerifFamily(_ norm: String) -> Bool {
        guard !norm.contains("sans") else { return false }
        return ["times", "cambria", "georgia", "mincho", "serif"].contains { norm.contains($0) }
    }

    private static func selectFontVariant(
        regular: String, bold: String, italic: String, boldItalic: String, isBold: Bool, isItalic: Bool
    ) -> String {
        if isBold && isItalic { return boldItalic }
        if isBold { return bold }
        if isItalic { return italic }
        return regular
    }

    // Official Adobe Core 14 AFM glyph widths (1/1000 em) for ASCII 0x20...0x7E (95 entries each)
    private static let afmHelvetica: [UInt16] = [
        278, 278, 355, 556, 556, 889, 667, 191, 333, 333, 389, 584, 278, 333, 278, 278,
        556, 556, 556, 556, 556, 556, 556, 556, 556, 556, 278, 278, 584, 584, 584, 556,
        1015, 667, 667, 722, 722, 667, 611, 778, 722, 278, 500, 667, 556, 833, 722, 778,
        667, 778, 722, 667, 611, 722, 667, 944, 667, 667, 611, 278, 278, 278, 469, 556,
        333, 556, 556, 500, 556, 556, 278, 556, 556, 222, 222, 500, 222, 833, 556, 556,
        556, 556, 333, 500, 278, 556, 500, 722, 500, 500, 500, 334, 260, 334, 584
    ]

    private static let afmHelveticaBold: [UInt16] = [
        278, 333, 474, 556, 556, 889, 722, 238, 333, 333, 389, 584, 278, 333, 278, 278,
        556, 556, 556, 556, 556, 556, 556, 556, 556, 556, 333, 333, 584, 584, 584, 611,
        975, 722, 722, 722, 722, 667, 611, 778, 722, 278, 556, 722, 611, 833, 722, 778,
        667, 778, 722, 667, 611, 722, 667, 944, 667, 667, 611, 333, 278, 333, 584, 556,
        333, 556, 611, 556, 611, 556, 333, 611, 611, 278, 278, 556, 278, 889, 611, 611,
        611, 611, 389, 556, 333, 611, 556, 778, 556, 556, 500, 389, 280, 389, 584
    ]

    private static let afmTimesRoman: [UInt16] = [
        250, 333, 408, 500, 500, 833, 778, 180, 333, 333, 500, 564, 250, 333, 250, 278,
        500, 500, 500, 500, 500, 500, 500, 500, 500, 500, 278, 278, 564, 564, 564, 444,
        921, 722, 667, 667, 722, 611, 556, 722, 722, 333, 389, 722, 611, 889, 722, 722,
        556, 722, 667, 556, 611, 722, 722, 944, 722, 722, 611, 333, 278, 333, 469, 500,
        333, 444, 500, 444, 500, 444, 333, 500, 500, 278, 278, 500, 278, 778, 500, 500,
        500, 500, 333, 389, 278, 500, 500, 722, 500, 500, 444, 480, 200, 480, 541
    ]

    private static let afmTimesBold: [UInt16] = [
        250, 333, 555, 500, 500, 1000, 833, 278, 333, 333, 500, 570, 250, 333, 250, 278,
        500, 500, 500, 500, 500, 500, 500, 500, 500, 500, 333, 333, 570, 570, 570, 500,
        930, 722, 667, 722, 722, 667, 611, 778, 778, 389, 500, 778, 667, 944, 722, 778,
        611, 778, 722, 556, 667, 722, 722, 1000, 722, 722, 667, 333, 278, 333, 581, 500,
        333, 500, 556, 444, 556, 444, 333, 500, 556, 278, 333, 556, 278, 833, 556, 500,
        556, 556, 444, 389, 333, 556, 500, 722, 500, 500, 444, 394, 220, 394, 520
    ]

    private static let afmTimesItalic: [UInt16] = [
        250, 333, 420, 500, 500, 833, 778, 214, 333, 333, 500, 675, 250, 333, 250, 278,
        500, 500, 500, 500, 500, 500, 500, 500, 500, 500, 333, 333, 675, 675, 675, 500,
        920, 611, 611, 667, 722, 611, 611, 722, 722, 333, 444, 667, 556, 833, 667, 722,
        611, 722, 611, 500, 556, 722, 611, 833, 611, 556, 556, 389, 278, 389, 422, 500,
        333, 500, 500, 444, 500, 444, 278, 500, 500, 278, 278, 444, 278, 722, 500, 500,
        500, 500, 389, 389, 278, 500, 444, 667, 444, 444, 389, 400, 275, 400, 541
    ]

    private static let afmTimesBoldItalic: [UInt16] = [
        250, 389, 555, 500, 500, 833, 778, 278, 333, 333, 500, 570, 250, 333, 250, 278,
        500, 500, 500, 500, 500, 500, 500, 500, 500, 500, 333, 333, 570, 570, 570, 500,
        832, 667, 667, 667, 722, 667, 667, 722, 778, 389, 500, 667, 611, 889, 722, 722,
        611, 722, 667, 556, 611, 722, 667, 889, 667, 611, 611, 333, 278, 333, 570, 500,
        333, 500, 500, 444, 500, 444, 333, 500, 556, 278, 278, 500, 278, 778, 556, 500,
        500, 500, 389, 389, 278, 556, 444, 667, 500, 444, 389, 348, 220, 348, 570
    ]

    static func standard14AdvanceFactor(for ch: Character, baseFont: String) -> Double {
        if baseFont.hasPrefix("Courier") { return 0.600 }
        if ch == "\t" { return 1.112 }
        guard let scalar = ch.unicodeScalars.first?.value else { return 0.556 }
        if scalar >= 0x20 && scalar <= 0x7E {
            let idx = Int(scalar - 0x20)
            let table: [UInt16] = switch baseFont {
            case "Helvetica-Bold", "Helvetica-BoldOblique": afmHelveticaBold
            case "Times-Roman": afmTimesRoman
            case "Times-Bold": afmTimesBold
            case "Times-Italic": afmTimesItalic
            case "Times-BoldItalic": afmTimesBoldItalic
            default: afmHelvetica
            }
            return Double(table[idx]) / 1000.0
        }
        if scalar == 0x00A0 {
            return baseFont.hasPrefix("Times") ? 0.250 : 0.278
        }
        return standard14WinAnsiExtendedFactor(scalar: scalar, isBold: baseFont.contains("Bold"))
    }

    private static func standard14WinAnsiExtendedFactor(scalar: UInt32, isBold: Bool) -> Double {
        switch scalar {
        case 0x2013, 0x00AD: return 0.556
        case 0x2014, 0x2026, 0x2122, 0x0152: return 1.000
        case 0x2018, 0x2019, 0x201A, 0x00A1, 0x00A6: return 0.278
        case 0x201C, 0x201D, 0x201E: return 0.500
        case 0x2022: return 0.350
        default: return isBold ? 0.611 : 0.556
        }
    }
}
