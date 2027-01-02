import Foundation

struct PDFGlyphUsageKey: Hashable, Sendable {
    let glyphID: UInt16
    let utf16Units: [UInt16]
}

struct PDFFallbackGlyphEntry: Sendable {
    let utf16Units: [UInt16]
    let width1000: Int
}

/// Builds a self-contained, spec-valid TrueType (`0x00010000`) SFNT `/FontFile2` binary for `.cidFallbackCJK`
/// so PDF 1.4 documents remain 100% embedded, extractable, and renderable in zero-font / WASI environments.
enum PDFSyntheticFallbackFont {
    static func buildTrueTypeData(entriesByCode: [UInt16: PDFFallbackGlyphEntry]) -> Data {
        let maxCode = Int(entriesByCode.keys.max() ?? 1)
        let numGlyphs = min(65_535, max(2, maxCode + 1))

        var glyf = Data()
        var loca = Data()
        var hmtx = Data()
        loca.reserveCapacity((numGlyphs + 1) * 4)
        hmtx.reserveCapacity(numGlyphs * 4)

        var maxAdv = 1_000
        for gid in 0..<numGlyphs {
            appendU32(UInt32(glyf.count), into: &loca)
            let entry = gid == 0 ? nil : entriesByCode[UInt16(gid)]
            let adv = max(250, min(2_000, entry?.width1000 ?? 1_000))
            if adv > maxAdv { maxAdv = adv }
            let isSpace = entry.map { isBlank($0.utf16Units) } ?? false
            appendU16(UInt16(adv), into: &hmtx)
            appendI16(isSpace ? 0 : 80, into: &hmtx)
            if !isSpace {
                appendRectGlyph(advance: adv, into: &glyf)
            }
        }
        appendU32(UInt32(glyf.count), into: &loca)

        let tables: [(tag: UInt32, bytes: Data)] = [
            (0x636D_6170, buildMinimalCmap()),
            (0x676C_7966, glyf),
            (0x6865_6164, buildHead()),
            (0x6868_6561, buildHhea(numGlyphs: numGlyphs, maxAdvance: maxAdv)),
            (0x686D_7478, hmtx),
            (0x6C6F_6361, loca),
            (0x6D61_7870, buildMaxp(numGlyphs: numGlyphs)),
            (0x706F_7374, buildPost())
        ]
        return packSFNT(tables: tables)
    }

    /// Whether the font shows nothing for a character. It has a rectangle for all others, also for rare kinds of space.
    static func isBlank(_ units: [UInt16]) -> Bool {
        guard units.count == 1 else { return false }
        return units[0] == 0x0020 || units[0] == 0x00A0 || units[0] == 0x3000 || units[0] == 0x0009
    }

    private static func appendRectGlyph(advance: Int, into out: inout Data) {
        let xMin: Int16 = 80
        let xMax = Int16(max(160, advance - 80))
        let yMin: Int16 = 40
        let yMax: Int16 = 740
        let dx = xMax - xMin
        let dy = yMax - yMin

        appendI16(1, into: &out)
        appendI16(xMin, into: &out)
        appendI16(yMin, into: &out)
        appendI16(xMax, into: &out)
        appendI16(yMax, into: &out)
        appendU16(3, into: &out)
        appendU16(0, into: &out)
        out.append(contentsOf: [0x01, 0x01, 0x01, 0x01])
        appendI16(xMin, into: &out)
        appendI16(0, into: &out)
        appendI16(dx, into: &out)
        appendI16(0, into: &out)
        appendI16(yMin, into: &out)
        appendI16(dy, into: &out)
        appendI16(0, into: &out)
        appendI16(-dy, into: &out)
        out.append(contentsOf: [0x00, 0x00])
    }

    private static func buildMinimalCmap() -> Data {
        var d = Data()
        appendU16(0, into: &d)
        appendU16(1, into: &d)
        appendU16(3, into: &d)
        appendU16(1, into: &d)
        appendU32(12, into: &d)
        appendU16(4, into: &d)
        appendU16(24, into: &d)
        appendU16(0, into: &d)
        appendU16(2, into: &d)
        appendU16(2, into: &d)
        appendU16(0, into: &d)
        appendU16(0, into: &d)
        appendU16(0xFFFF, into: &d)
        appendU16(0, into: &d)
        appendU16(0xFFFF, into: &d)
        appendI16(1, into: &d)
        appendU16(0, into: &d)
        return d
    }

    private static func buildHead() -> Data {
        var d = Data()
        appendU32(0x0001_0000, into: &d)
        appendU32(0x0001_0000, into: &d)
        appendU32(0, into: &d)
        appendU32(0x5F0F_3CF5, into: &d)
        appendU16(0x000B, into: &d)
        appendU16(1_000, into: &d)
        d.append(contentsOf: [UInt8](repeating: 0, count: 16))
        appendI16(0, into: &d)
        appendI16(-200, into: &d)
        appendI16(1_000, into: &d)
        appendI16(880, into: &d)
        appendU16(0, into: &d)
        appendU16(8, into: &d)
        appendI16(2, into: &d)
        appendI16(1, into: &d)
        appendI16(0, into: &d)
        return d
    }

    private static func buildHhea(numGlyphs: Int, maxAdvance: Int) -> Data {
        var d = Data()
        appendU32(0x0001_0000, into: &d)
        appendI16(880, into: &d)
        appendI16(-120, into: &d)
        appendI16(0, into: &d)
        appendU16(UInt16(maxAdvance), into: &d)
        appendI16(0, into: &d)
        appendI16(0, into: &d)
        appendI16(Int16(clamping: maxAdvance), into: &d)
        appendI16(1, into: &d)
        appendI16(0, into: &d)
        appendI16(0, into: &d)
        d.append(contentsOf: [UInt8](repeating: 0, count: 10))
        appendU16(UInt16(numGlyphs), into: &d)
        return d
    }

    private static func buildMaxp(numGlyphs: Int) -> Data {
        var d = Data()
        appendU32(0x0001_0000, into: &d)
        appendU16(UInt16(numGlyphs), into: &d)
        appendU16(4, into: &d)
        appendU16(1, into: &d)
        appendU16(0, into: &d)
        appendU16(0, into: &d)
        appendU16(1, into: &d)
        d.append(contentsOf: [UInt8](repeating: 0, count: 18))
        return d
    }

    private static func buildPost() -> Data {
        var d = Data()
        appendU32(0x0003_0000, into: &d)
        appendU32(0, into: &d)
        appendI16(-100, into: &d)
        appendI16(50, into: &d)
        appendU32(0, into: &d)
        d.append(contentsOf: [UInt8](repeating: 0, count: 16))
        return d
    }

    private static func packSFNT(tables: [(tag: UInt32, bytes: Data)]) -> Data {
        let numT = tables.count
        var (entrySel, searchRange) = (0, 16)
        while searchRange * 2 <= numT * 16 { searchRange *= 2; entrySel += 1 }
        let rangeShift = numT * 16 - searchRange
        let dirBytes = 12 + numT * 16

        var header = Data()
        appendU32(0x0001_0000, into: &header)
        appendU16(UInt16(numT), into: &header)
        appendU16(UInt16(searchRange), into: &header)
        appendU16(UInt16(entrySel), into: &header)
        appendU16(UInt16(max(0, rangeShift)), into: &header)

        var payload = Data()
        var payloadSum: UInt32 = 0
        var headAdjPos: Int?
        for item in tables {
            let off = dirBytes + payload.count
            var chunk = item.bytes
            let pad = (4 - (chunk.count % 4)) % 4
            if pad > 0 { chunk.append(contentsOf: [UInt8](repeating: 0, count: pad)) }
            if item.tag == 0x6865_6164 { headAdjPos = off + 8 }
            let csum = SFNTFontFace.computeOpenTypeChecksum(chunk)
            payloadSum &+= csum
            payload.append(chunk)
            appendU32(item.tag, into: &header)
            appendU32(csum, into: &header)
            appendU32(UInt32(off), into: &header)
            appendU32(UInt32(item.bytes.count), into: &header)
        }

        let totalSum = SFNTFontFace.computeOpenTypeChecksum(header) &+ payloadSum
        header.append(payload)
        if let adjPos = headAdjPos, adjPos + 4 <= header.count {
            let adj = 0xB1B0_AFBA &- totalSum
            header[adjPos] = UInt8((adj >> 24) & 0xFF)
            header[adjPos + 1] = UInt8((adj >> 16) & 0xFF)
            header[adjPos + 2] = UInt8((adj >> 8) & 0xFF)
            header[adjPos + 3] = UInt8(adj & 0xFF)
        }
        return header
    }

    private static func appendU16(_ v: UInt16, into d: inout Data) {
        d.append(UInt8((v >> 8) & 0xFF))
        d.append(UInt8(v & 0xFF))
    }

    private static func appendI16(_ v: Int16, into d: inout Data) {
        appendU16(UInt16(bitPattern: v), into: &d)
    }

    private static func appendU32(_ v: UInt32, into d: inout Data) {
        d.append(UInt8((v >> 24) & 0xFF))
        d.append(UInt8((v >> 16) & 0xFF))
        d.append(UInt8((v >> 8) & 0xFF))
        d.append(UInt8(v & 0xFF))
    }
}
