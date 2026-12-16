import Foundation
import SwiftOfficeCore

/// Unified SFNT font face parser supporting TrueType (`'glyf'` + `'loca'`), OpenType CFF (`'OTTO'` / `'CFF '`),
/// and TrueType/OpenType Collections (`'ttcf'`, `.ttc` / `.otc`) directly over zero-copy `Data` slices.
package final class SFNTFontFace: Sendable {
    struct TableSlice: Sendable {
        let offset: Int
        let length: Int
        var end: Int { offset + length }
    }

    package let containerData: Data
    private let baseIndex: Int
    private let dataLength: Int
    private let directoryOffset: Int
    private let tables: [UInt32: TableSlice]

    package let familyName: String
    package let typographicFamilyName: String
    package let subfamilyName: String
    package let fullName: String
    package let postScriptName: String
    package let localizedNames: [String]
    package let isBoldFace: Bool
    package let isItalicFace: Bool
    package let isFixedPitch: Bool
    package let italicAngle: Double

    package let unitsPerEm: Int
    package let ascent: Int
    package let descent: Int
    package let lineGap: Int
    package let capHeight: Int
    package let bbox: (xMin: Int, yMin: Int, xMax: Int, yMax: Int)
    package let numGlyphs: Int
    private let indexToLocFormat: Int
    private let numberOfHMetrics: Int

    private let cmapFormat4Offset: Int?
    private let cmapFormat12Offset: Int?
    private let cmapFormat14Offset: Int?
    private let hmtxSlice: TableSlice
    private let locaSlice: TableSlice?
    private let glyfSlice: TableSlice?
    private let cffSlice: TableSlice?
    private let cffTable: CFFTable?

    package var hasCFF: Bool { cffTable != nil && cffSlice != nil }
    package var isCIDKeyedCFF: Bool { cffTable?.isCIDKeyed == true }
    package var hasTrueTypeOutlines: Bool { glyfSlice != nil && locaSlice != nil }

    package static func parseFaces(from data: Data, familyAlias: String? = nil) -> [SFNTFontFace] {
        guard data.count >= 16 else { return [] }
        let tag = u32BE(data, 0)
        if tag == 0x7474_6366 {
            let count = min(64, Int(u32BE(data, 8)))
            guard count > 0, 12 + count * 4 <= data.count else { return [] }
            var faces = [SFNTFontFace]()
            faces.reserveCapacity(count)
            for idx in 0..<count {
                let dirOff = Int(u32BE(data, 12 + idx * 4))
                if let face = SFNTFontFace(data: data, directoryOffset: dirOff, familyAlias: familyAlias) {
                    faces.append(face)
                }
            }
            return faces
        }
        guard tag == 0x0001_0000 || tag == 0x7472_7565 || tag == 0x4F54_544F,
              let face = SFNTFontFace(data: data, directoryOffset: 0, familyAlias: familyAlias) else {
            return []
        }
        return [face]
    }

    private init?(data: Data, directoryOffset dirOff: Int, familyAlias: String?) {
        guard let dir = Self.parseTableDirectory(in: data, directoryOffset: dirOff),
              let head = dir[0x6865_6164], head.length >= 54,
              let hhea = dir[0x6868_6561], hhea.length >= 36,
              let maxp = dir[0x6D61_7870], maxp.length >= 6,
              let hmtx = dir[0x686D_7478], hmtx.length >= 4,
              let cmap = dir[0x636D_6170], cmap.length >= 4 else {
            return nil
        }

        let glyf = dir[0x676C_7966]
        let loca = dir[0x6C6F_6361]
        let cffS = dir[0x4346_4620]
        let parsedCFF = (cffS != nil && (cffS?.length ?? 0) >= 16)
            ? CFFTable(containerData: data, tableOffset: cffS!.offset, tableLength: cffS!.length)
            : nil
        guard (glyf != nil && loca != nil) || parsedCFF != nil else { return nil }

        let cmaps = Self.locateCmapSubtables(in: data, cmap: cmap)
        guard cmaps.fmt4 != nil || cmaps.fmt12 != nil else { return nil }

        self.containerData = data
        self.baseIndex = data.startIndex
        self.dataLength = data.count
        self.directoryOffset = dirOff
        self.tables = dir
        self.hmtxSlice = hmtx
        self.locaSlice = loca
        self.glyfSlice = glyf
        self.cffSlice = cffS
        self.cffTable = parsedCFF
        self.cmapFormat4Offset = cmaps.fmt4
        self.cmapFormat12Offset = cmaps.fmt12
        self.cmapFormat14Offset = cmaps.fmt14

        let upm = Int(Self.u16BE(data, head.offset + 18))
        self.unitsPerEm = (16...16_384).contains(upm) ? upm : 1_000
        self.bbox = (
            Int(Self.i16BE(data, head.offset + 36)), Int(Self.i16BE(data, head.offset + 38)),
            Int(Self.i16BE(data, head.offset + 40)), Int(Self.i16BE(data, head.offset + 42))
        )
        let macStyle = Self.u16BE(data, head.offset + 44)
        self.indexToLocFormat = Int(Self.i16BE(data, head.offset + 50))
        self.numGlyphs = max(1, Int(Self.u16BE(data, maxp.offset + 4)))
        self.numberOfHMetrics = max(1, Int(Self.u16BE(data, hhea.offset + 34)))

        let metrics = Self.extractMetricsAndStyle(
            in: data, hhea: hhea, os2: dir[0x4F53_2F32], post: dir[0x706F_7374],
            upm: self.unitsPerEm, macStyle: macStyle
        )
        (self.ascent, self.descent, self.lineGap, self.capHeight) = (
            metrics.ascent, metrics.descent, metrics.lineGap, metrics.capHeight
        )
        (self.italicAngle, self.isFixedPitch) = (metrics.italicAngle, metrics.isFixedPitch)

        let names = Self.parseNames(in: data, nameSlice: dir[0x6E61_6D65], alias: familyAlias)
        (self.familyName, self.typographicFamilyName, self.subfamilyName) = (
            names.family, names.typoFamily, names.subfamily
        )
        (self.fullName, self.postScriptName, self.localizedNames) = (
            names.full, names.postScript, names.localized
        )
        let (subBold, subItalic) = Self.styleFlags(fromSubfamily: names.subfamily)
        self.isBoldFace = metrics.isBold || subBold
        self.isItalicFace = metrics.isItalic || subItalic
    }
}

// MARK: - Metrics, Names, CMap & PDF Stream Extraction

extension SFNTFontFace {
    private struct ExtractedMetrics {
        let ascent, descent, lineGap, capHeight: Int
        let isBold, isItalic, isFixedPitch: Bool
        let italicAngle: Double
    }

    private struct ExtractedNames {
        let family, typoFamily, subfamily, full, postScript: String
        let localized: [String]
    }

    @inline(__always)
    private func byte(_ off: Int) -> UInt8 { containerData[baseIndex + off] }

    @inline(__always)
    private func u16At(_ off: Int) -> UInt16 {
        let pos = baseIndex + off
        return (UInt16(containerData[pos]) << 8) | UInt16(containerData[pos + 1])
    }

    @inline(__always)
    private func i16At(_ off: Int) -> Int16 { Int16(bitPattern: u16At(off)) }

    @inline(__always)
    private func u24At(_ off: Int) -> UInt32 {
        let pos = baseIndex + off
        return (UInt32(containerData[pos]) << 16) | (UInt32(containerData[pos + 1]) << 8) | UInt32(containerData[pos + 2])
    }

    @inline(__always)
    private func u32At(_ off: Int) -> UInt32 {
        let pos = baseIndex + off
        return (UInt32(containerData[pos]) << 24) | (UInt32(containerData[pos + 1]) << 16)
            | (UInt32(containerData[pos + 2]) << 8) | UInt32(containerData[pos + 3])
    }

    @inline(__always)
    static func u16BE(_ raw: Data, _ off: Int) -> UInt16 {
        let pos = raw.startIndex + off
        return (UInt16(raw[pos]) << 8) | UInt16(raw[pos + 1])
    }

    @inline(__always)
    static func i16BE(_ raw: Data, _ off: Int) -> Int16 { Int16(bitPattern: u16BE(raw, off)) }

    @inline(__always)
    static func u32BE(_ raw: Data, _ off: Int) -> UInt32 {
        let pos = raw.startIndex + off
        return (UInt32(raw[pos]) << 24) | (UInt32(raw[pos + 1]) << 16)
            | (UInt32(raw[pos + 2]) << 8) | UInt32(raw[pos + 3])
    }

    private static func styleFlags(fromSubfamily sub: String) -> (bold: Bool, italic: Bool) {
        let low = sub.lowercased()
        return (
            low.contains("bold") || low.contains("heavy") || low.contains("black"),
            low.contains("italic") || low.contains("oblique")
        )
    }

    private static func parseTableDirectory(in raw: Data, directoryOffset dirOff: Int) -> [UInt32: TableSlice]? {
        let len = raw.count
        guard dirOff >= 0, dirOff + 12 <= len else { return nil }
        let sfntVersion = u32BE(raw, dirOff)
        guard sfntVersion == 0x0001_0000 || sfntVersion == 0x7472_7565 || sfntVersion == 0x4F54_544F else {
            return nil
        }
        let numTables = Int(u16BE(raw, dirOff + 4))
        guard numTables > 0, numTables <= 256, dirOff + 12 + numTables * 16 <= len else { return nil }
        var dir = [UInt32: TableSlice](minimumCapacity: numTables)
        for idx in 0..<numTables {
            let rec = dirOff + 12 + idx * 16
            let (tOff, tLen) = (Int(u32BE(raw, rec + 8)), Int(u32BE(raw, rec + 12)))
            if tOff >= 0 && tLen >= 0 && tOff <= len - tLen {
                dir[u32BE(raw, rec)] = TableSlice(offset: tOff, length: tLen)
            }
        }
        return dir
    }

    private static func extractMetricsAndStyle(
        in raw: Data, hhea: TableSlice, os2: TableSlice?, post: TableSlice?, upm: Int, macStyle: UInt16
    ) -> ExtractedMetrics {
        var asc = Int(i16BE(raw, hhea.offset + 4))
        var desc = Int(i16BE(raw, hhea.offset + 6))
        let lGap = Int(i16BE(raw, hhea.offset + 8))
        var cap = Int((Double(upm) * 0.70).rounded())
        var bold = (macStyle & 0x01) != 0
        var italic = (macStyle & 0x02) != 0

        if let os2, os2.length >= 72 {
            let weight = u16BE(raw, os2.offset + 4)
            let fsSel = u16BE(raw, os2.offset + 62)
            bold = bold || weight >= 600 || (fsSel & 0x20) != 0
            italic = italic || (fsSel & 0x01) != 0 || (fsSel & 0x200) != 0
            let typoAsc = Int(i16BE(raw, os2.offset + 68))
            let typoDesc = Int(i16BE(raw, os2.offset + 70))
            if asc <= 0 && typoAsc > 0 { asc = typoAsc }
            if desc >= 0 && typoDesc < 0 { desc = typoDesc }
            if u16BE(raw, os2.offset) >= 2 && os2.length >= 90 {
                let sCap = Int(i16BE(raw, os2.offset + 88))
                if sCap > 0 { cap = sCap }
            }
        }
        if asc <= 0 { asc = Int((Double(upm) * 0.80).rounded()) }
        if desc >= 0 { desc = -Int((Double(upm) * 0.20).rounded()) }

        var (angle, fixed) = (0.0, false)
        if let post, post.length >= 16 {
            angle = Double(Int32(bitPattern: u32BE(raw, post.offset + 4))) / 65536.0
            fixed = u32BE(raw, post.offset + 12) != 0
        }
        return ExtractedMetrics(
            ascent: asc, descent: desc, lineGap: lGap, capHeight: cap,
            isBold: bold, isItalic: italic, isFixedPitch: fixed, italicAngle: angle
        )
    }

    private static let wantedNameIDs: Set<UInt16> = [1, 2, 4, 6, 16, 17]
    private static let indexedLocalizedNameIDs: Set<UInt16> = [1, 2, 4, 16]

    private static func collectNameEntries(
        in raw: Data, nameSlice: TableSlice?
    ) -> (primary: [UInt16: String], localized: [String]) {
        guard let ns = nameSlice, ns.length >= 6 else { return ([:], []) }
        var entries = [UInt16: String]()
        var scores = [UInt16: Int]()
        var localized = [String]()
        var seenLoc = Set<String>()
        let count = min(512, Int(u16BE(raw, ns.offset + 2)))
        let strBase = ns.offset + Int(u16BE(raw, ns.offset + 4))
        for idx in 0..<count {
            let rec = ns.offset + 6 + idx * 12
            guard rec + 12 <= ns.end else { break }
            let nameID = u16BE(raw, rec + 6)
            guard wantedNameIDs.contains(nameID) else { continue }
            let (platform, encoding, lang) = (u16BE(raw, rec), u16BE(raw, rec + 2), u16BE(raw, rec + 4))
            let (sLen, sOff) = (Int(u16BE(raw, rec + 8)), strBase + Int(u16BE(raw, rec + 10)))
            guard sLen > 0, sOff >= ns.offset, sOff + sLen <= ns.end,
                  let decoded = decodeNameString(
                      in: raw, offset: sOff, length: sLen, platform: platform, encoding: encoding
                  ),
                  !decoded.isEmpty else { continue }
            if indexedLocalizedNameIDs.contains(nameID), seenLoc.insert(decoded).inserted {
                localized.append(decoded)
            }
            let score = if platform == 3 && lang == 0x0409 {
                4
            } else if (platform == 3 && (lang & 0xFF) == 9) || platform == 0 {
                3
            } else if platform == 1 && lang == 0 {
                2
            } else {
                1
            }
            if score > (scores[nameID] ?? 0) {
                entries[nameID] = decoded
                scores[nameID] = score
            }
        }
        return (entries, localized)
    }

    private static func parseNames(in raw: Data, nameSlice: TableSlice?, alias: String?) -> ExtractedNames {
        let (entries, localized) = collectNameEntries(in: raw, nameSlice: nameSlice)
        let fam = alias?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
            ?? entries[16] ?? entries[1] ?? "OfficeSans"
        let typo = entries[16] ?? fam
        let sub = entries[17] ?? entries[2] ?? "Regular"
        let full = entries[4] ?? "\(fam) \(sub)"
        let cleanPS = sanitizePostScriptName(entries[6] ?? fam)
        return ExtractedNames(
            family: fam, typoFamily: typo, subfamily: sub,
            full: full, postScript: cleanPS, localized: localized
        )
    }

    private static func decodeNameString(
        in raw: Data, offset: Int, length: Int, platform: UInt16, encoding: UInt16
    ) -> String? {
        if platform == 0 || (platform == 3 && (encoding == 0 || encoding == 1 || encoding == 10)) {
            guard length >= 2, length % 2 == 0 else { return nil }
            var units = [UInt16]()
            units.reserveCapacity(length / 2)
            var pos = offset
            while pos + 1 < offset + length {
                let u = u16BE(raw, pos)
                if u != 0 { units.append(u) }
                pos += 2
            }
            return String(utf16CodeUnits: units, count: units.count).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if platform == 1 && encoding == 0 {
            let start = raw.startIndex + offset
            let slice = raw[start..<(start + length)].filter { $0 >= 0x20 && $0 < 0x7F }
            return String(decoding: slice, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return nil
    }

    private static func sanitizePostScriptName(_ raw: String) -> String {
        let forbidden: Set<UInt8> = [0x20, 0x28, 0x29, 0x3C, 0x3E, 0x5B, 0x5D, 0x7B, 0x7D, 0x2F, 0x25]
        let bytes = raw.utf8.filter { $0 > 0x20 && $0 < 0x7F && !forbidden.contains($0) }
        return bytes.isEmpty ? "EmbeddedOfficeFont" : String(decoding: bytes, as: UTF8.self)
    }

    private static func locateCmapSubtables(
        in raw: Data, cmap: TableSlice
    ) -> (fmt4: Int?, fmt12: Int?, fmt14: Int?) {
        let numSub = min(64, Int(u16BE(raw, cmap.offset + 2)))
        var (best4, best4Score): (Int?, Int) = (nil, -1)
        var (best12, best12Score): (Int?, Int) = (nil, -1)
        var best14: Int?

        for idx in 0..<numSub {
            let rec = cmap.offset + 4 + idx * 8
            guard rec + 8 <= cmap.end else { break }
            let (plat, enc) = (u16BE(raw, rec), u16BE(raw, rec + 2))
            let subOff = cmap.offset + Int(u32BE(raw, rec + 4))
            guard subOff >= cmap.offset, subOff + 6 <= cmap.end else { continue }
            let fmt = u16BE(raw, subOff)
            if fmt == 4 {
                let score = (plat == 3 && enc == 1) ? 100 : (plat == 0 ? 90 : (plat == 3 && enc == 0 ? 50 : 10))
                if score > best4Score { (best4, best4Score) = (subOff, score) }
            } else if fmt == 12 && subOff + 16 <= cmap.end {
                let score = (plat == 3 && enc == 10) ? 100 : (plat == 0 ? 95 : 20)
                if score > best12Score { (best12, best12Score) = (subOff, score) }
            } else if fmt == 14 && subOff + 10 <= cmap.end {
                best14 = subOff
            }
        }
        return (best4, best12, best14)
    }

    package func glyphID(for scalar: UInt32) -> UInt16? {
        if let off12 = cmapFormat12Offset, let gid = lookupFormat12(scalar: scalar, subtableOffset: off12), gid != 0 {
            return gid
        }
        if scalar <= 0xFFFF, let off4 = cmapFormat4Offset,
           let gid = lookupFormat4(code: UInt16(scalar), subtableOffset: off4), gid != 0 {
            return gid
        }
        return nil
    }

    /// Resolves a Unicode Variation Sequence (`baseScalar` + `variationSelector`) via `'cmap'` Format 14.
    package func glyphID(for baseScalar: UInt32, variationSelector: UInt32) -> UInt16? {
        guard let off14 = cmapFormat14Offset else { return nil }
        return lookupFormat14(baseScalar: baseScalar, selector: variationSelector, subtableOffset: off14)
    }

    private func lookupFormat12(scalar: UInt32, subtableOffset off: Int) -> UInt16? {
        guard off + 16 <= dataLength else { return nil }
        let nGroups = Int(u32At(off + 12))
        let groupsBase = off + 16
        guard nGroups > 0, groupsBase + nGroups * 12 <= dataLength else { return nil }

        var (lo, hi) = (0, nGroups - 1)
        while lo <= hi {
            let mid = (lo + hi) >> 1
            let gOff = groupsBase + mid * 12
            let (startCode, endCode) = (u32At(gOff), u32At(gOff + 4))
            if scalar < startCode {
                hi = mid - 1
            } else if scalar > endCode {
                lo = mid + 1
            } else {
                let gid = u32At(gOff + 8) &+ (scalar &- startCode)
                return gid <= UInt32(UInt16.max) ? UInt16(gid) : nil
            }
        }
        return nil
    }

    private func lookupFormat4(code: UInt16, subtableOffset off: Int) -> UInt16? {
        guard off + 14 <= dataLength else { return nil }
        let segCountX2 = Int(u16At(off + 6))
        let segCount = segCountX2 / 2
        let endBase = off + 14
        let startBase = endBase + segCountX2 + 2
        let deltaBase = startBase + segCountX2
        let rangeBase = deltaBase + segCountX2
        guard segCount > 0, rangeBase + segCountX2 <= dataLength else { return nil }

        var (lo, hi) = (0, segCount - 1)
        while lo <= hi {
            let mid = (lo + hi) >> 1
            let (endCode, startCode) = (u16At(endBase + mid * 2), u16At(startBase + mid * 2))
            if code > endCode {
                lo = mid + 1
            } else if code < startCode {
                hi = mid - 1
            } else {
                let delta = Int(i16At(deltaBase + mid * 2))
                let rangePos = rangeBase + mid * 2
                let rangeOff = Int(u16At(rangePos))
                if rangeOff == 0 {
                    return UInt16((Int(code) + delta) & 0xFFFF)
                }
                let glyphPos = rangePos + rangeOff + Int(code - startCode) * 2
                guard glyphPos + 2 <= dataLength else { return nil }
                let rawGID = u16At(glyphPos)
                return rawGID == 0 ? 0 : UInt16((Int(rawGID) + delta) & 0xFFFF)
            }
        }
        return nil
    }

    private func lookupFormat14(baseScalar: UInt32, selector: UInt32, subtableOffset off: Int) -> UInt16? {
        guard off + 10 <= dataLength else { return nil }
        let nRecs = Int(u32At(off + 6))
        let recsBase = off + 10
        guard nRecs > 0, recsBase + nRecs * 11 <= dataLength else { return nil }

        var (lo, hi, matchedRec): (Int, Int, Int?) = (0, nRecs - 1, nil)
        while lo <= hi {
            let mid = (lo + hi) >> 1
            let rOff = recsBase + mid * 11
            let recSel = u24At(rOff)
            if selector < recSel {
                hi = mid - 1
            } else if selector > recSel {
                lo = mid + 1
            } else {
                matchedRec = rOff
                break
            }
        }
        guard let recOff = matchedRec else { return nil }

        let (defRel, nonDefRel) = (Int(u32At(recOff + 3)), Int(u32At(recOff + 7)))
        if nonDefRel > 0, let gid = searchNonDefaultUVS(baseScalar: baseScalar, at: off + nonDefRel) {
            return gid != 0 ? gid : nil
        }
        if defRel > 0, matchesDefaultUVSRange(baseScalar: baseScalar, at: off + defRel) {
            return glyphID(for: baseScalar)
        }
        return nil
    }

    private func searchNonDefaultUVS(baseScalar: UInt32, at tableOff: Int) -> UInt16? {
        guard tableOff + 4 <= dataLength else { return nil }
        let count = Int(u32At(tableOff))
        let base = tableOff + 4
        guard count > 0, base + count * 5 <= dataLength else { return nil }
        var (lo, hi) = (0, count - 1)
        while lo <= hi {
            let mid = (lo + hi) >> 1
            let eOff = base + mid * 5
            let uv = u24At(eOff)
            if baseScalar < uv {
                hi = mid - 1
            } else if baseScalar > uv {
                lo = mid + 1
            } else {
                return u16At(eOff + 3)
            }
        }
        return nil
    }

    private func matchesDefaultUVSRange(baseScalar: UInt32, at tableOff: Int) -> Bool {
        guard tableOff + 4 <= dataLength else { return false }
        let count = Int(u32At(tableOff))
        let base = tableOff + 4
        guard count > 0, base + count * 4 <= dataLength else { return false }
        for idx in 0..<count {
            let eOff = base + idx * 4
            let startUV = u24At(eOff)
            if baseScalar >= startUV && baseScalar <= startUV + UInt32(byte(eOff + 3)) { return true }
        }
        return false
    }

    package func advanceWidth(for glyphID: UInt16) -> Int {
        let gid = min(Int(glyphID), numberOfHMetrics - 1)
        let pos = hmtxSlice.offset + max(0, gid) * 4
        guard pos + 2 <= hmtxSlice.end else { return unitsPerEm / 2 }
        return Int(u16At(pos))
    }

    package func scaledWidth1000(for glyphID: UInt16) -> Int {
        Int((Double(advanceWidth(for: glyphID)) * 1000.0 / Double(unitsPerEm)).rounded())
    }

    package func pdfCharacterCode(for glyphID: UInt16) -> UInt16 {
        cffTable?.pdfCharacterCode(forGlyphID: glyphID) ?? glyphID
    }

    package func ascentPoints(forSize fontSize: Double) -> Double {
        Double(max(1, ascent)) * fontSize / Double(unitsPerEm)
    }

    package func descentPoints(forSize fontSize: Double) -> Double {
        Double(abs(min(0, descent))) * fontSize / Double(unitsPerEm)
    }

    /// Raw `'CFF '` table slice (zero-copy `Data` slice).
    package var rawCFFTableData: Data? {
        guard let cffSlice else { return nil }
        return Data(containerData[(baseIndex + cffSlice.offset)..<(baseIndex + cffSlice.end)])
    }

    /// ISO 32000-1 Table 126 compliant CID-keyed (`ROS = Adobe-Identity-0`) CFF stream for `/Subtype /CIDFontType0C`.
    package func cidKeyedCFFData() -> Data? {
        cffTable?.cidKeyedCFFData(postScriptName: postScriptName, unitsPerEm: unitsPerEm, bbox: bbox)
    }

    /// Subset CID-keyed (`ROS = Adobe-Identity-0`) CFF stream mapping CIDs `1...N` 1-to-1 to `orderedOriginalGIDs`.
    package func subsetCIDKeyedCFFData(orderedOriginalGIDs: [UInt16]) -> Data? {
        cffTable?.subsetCIDKeyedCFFData(
            orderedOriginalGIDs: orderedOriginalGIDs,
            postScriptName: postScriptName,
            unitsPerEm: unitsPerEm,
            bbox: bbox
        )
    }

    /// Original CFF Top DICT `ROS` tuple when `isCIDKeyedCFF` is `true`.
    package var cffROS: (registry: String, ordering: String, supplement: Int)? {
        guard let cffTable, cffTable.isCIDKeyed else { return nil }
        return (cffTable.cidRegistry, cffTable.cidOrdering, cffTable.cidSupplement)
    }

    /// Standalone SFNT TrueType bytes for PDF `/FontFile2` embedding with valid 32-bit OpenType
    /// table checksums and `head.checkSumAdjustment` (`0xB1B0AFBA - totalSum`).
    package func standaloneTrueTypeData() -> Data? {
        guard hasTrueTypeOutlines else { return nil }
        let sortedTags = tables.keys.sorted()
        let numT = sortedTags.count
        guard numT > 0 else { return nil }

        var (entrySel, searchRange) = (0, 16)
        while searchRange * 2 <= numT * 16 { searchRange *= 2; entrySel += 1 }
        let rangeShift = numT * 16 - searchRange

        var out = Data()
        let dirBytes = 12 + numT * 16
        out.reserveCapacity(dirBytes + 65_536)
        appendU32BE(0x0001_0000, into: &out)
        appendU16BE(UInt16(numT), into: &out)
        appendU16BE(UInt16(searchRange), into: &out)
        appendU16BE(UInt16(entrySel), into: &out)
        appendU16BE(UInt16(max(0, rangeShift)), into: &out)

        var payload = Data()
        var payloadChecksumSum: UInt32 = 0
        var headAdjustmentPos: Int?

        for tag in sortedTags {
            guard let slice = tables[tag] else { continue }
            let newOff = dirBytes + payload.count
            let pad = (4 - (slice.length % 4)) % 4
            var chunk = Data(containerData[(baseIndex + slice.offset)..<(baseIndex + slice.end)])
            if pad > 0 { chunk.append(contentsOf: [UInt8](repeating: 0, count: pad)) }
            if tag == 0x6865_6164 && chunk.count >= 12 {
                let s = chunk.startIndex
                chunk[s + 8] = 0; chunk[s + 9] = 0; chunk[s + 10] = 0; chunk[s + 11] = 0
                headAdjustmentPos = newOff + 8
            }
            let tableSum = Self.computeOpenTypeChecksum(chunk)
            payloadChecksumSum &+= tableSum
            payload.append(chunk)

            appendU32BE(tag, into: &out)
            appendU32BE(tableSum, into: &out)
            appendU32BE(UInt32(newOff), into: &out)
            appendU32BE(UInt32(slice.length), into: &out)
        }

        let totalSum = Self.computeOpenTypeChecksum(out) &+ payloadChecksumSum
        out.append(payload)

        if let adjPos = headAdjustmentPos, adjPos + 4 <= out.count {
            let adj = 0xB1B0_AFBA &- totalSum
            let s = out.startIndex + adjPos
            out[s] = UInt8((adj >> 24) & 0xFF); out[s + 1] = UInt8((adj >> 16) & 0xFF)
            out[s + 2] = UInt8((adj >> 8) & 0xFF); out[s + 3] = UInt8(adj & 0xFF)
        }
        return out
    }

    static func computeOpenTypeChecksum(_ data: Data) -> UInt32 {
        var sum: UInt32 = 0
        let (start, count) = (data.startIndex, data.count)
        var pos = 0
        while pos + 3 < count {
            let b0 = UInt32(data[start + pos])
            let b1 = UInt32(data[start + pos + 1])
            let b2 = UInt32(data[start + pos + 2])
            let b3 = UInt32(data[start + pos + 3])
            sum &+= (b0 << 24) | (b1 << 16) | (b2 << 8) | b3
            pos += 4
        }
        if pos < count {
            var tail: UInt32 = 0
            for rem in 0..<4 {
                tail <<= 8
                if pos + rem < count { tail |= UInt32(data[start + pos + rem]) }
            }
            sum &+= tail
        }
        return sum
    }

    private func appendU16BE(_ val: UInt16, into out: inout Data) {
        out.append(UInt8((val >> 8) & 0xFF))
        out.append(UInt8(val & 0xFF))
    }

    private func appendU32BE(_ val: UInt32, into out: inout Data) {
        out.append(UInt8((val >> 24) & 0xFF))
        out.append(UInt8((val >> 16) & 0xFF))
        out.append(UInt8((val >> 8) & 0xFF))
        out.append(UInt8(val & 0xFF))
    }
}

// MARK: - TrueType ('glyf' + 'loca') & CFF Outline Extraction

extension SFNTFontFace {
    package func outlineSegments(for glyphID: UInt16) -> [CanvasPathSegment]? {
        if let cff = cffTable { return cff.outlineSegments(forGlyphID: glyphID) }
        return parseTrueTypeGlyph(glyphID: Int(glyphID), depth: 0)
    }

    private func locaGlyphRange(for gid: Int) -> (start: Int, end: Int)? {
        guard let loca = locaSlice, let glyf = glyfSlice, gid >= 0, gid < numGlyphs else { return nil }
        let (sRel, eRel): (Int, Int)
        if indexToLocFormat == 0 {
            let p = loca.offset + gid * 2
            guard p + 4 <= loca.end else { return nil }
            (sRel, eRel) = (Int(u16At(p)) * 2, Int(u16At(p + 2)) * 2)
        } else {
            let p = loca.offset + gid * 4
            guard p + 8 <= loca.end else { return nil }
            (sRel, eRel) = (Int(u32At(p)), Int(u32At(p + 4)))
        }
        guard eRel >= sRel, eRel <= glyf.length else { return nil }
        return (glyf.offset + sRel, glyf.offset + eRel)
    }

    private func parseTrueTypeGlyph(glyphID gid: Int, depth: Int) -> [CanvasPathSegment]? {
        guard depth <= 16, let range = locaGlyphRange(for: gid) else { return nil }
        if range.start == range.end { return [] }
        guard range.start + 10 <= range.end else { return nil }
        let contourCount = Int(i16At(range.start))
        if contourCount >= 0 {
            return parseSimpleTrueTypeGlyph(start: range.start, end: range.end, contourCount: contourCount)
        }
        return parseCompoundTrueTypeGlyph(start: range.start + 10, end: range.end, depth: depth)
    }

    private func parseSimpleTrueTypeGlyph(start: Int, end: Int, contourCount: Int) -> [CanvasPathSegment]? {
        guard contourCount > 0 else { return [] }
        let endsBase = start + 10
        guard endsBase + contourCount * 2 + 2 <= end else { return nil }
        var contourEnds = [Int]()
        contourEnds.reserveCapacity(contourCount)
        for idx in 0..<contourCount {
            let ptIdx = Int(u16At(endsBase + idx * 2))
            if let prev = contourEnds.last, ptIdx <= prev { return nil }
            contourEnds.append(ptIdx)
        }
        let pointCount = (contourEnds.last ?? -1) + 1
        guard pointCount > 0, pointCount <= 16_384 else { return nil }

        let insLenPos = endsBase + contourCount * 2
        var cursor = insLenPos + 2 + Int(u16At(insLenPos))
        guard cursor <= end,
              let flags = readTrueTypeFlags(pointCount: pointCount, cursor: &cursor, end: end),
              let xs = readTrueTypeCoords(
                  pointCount: pointCount, flags: flags,
                  shortBit: 0x02, sameOrPosBit: 0x10, cursor: &cursor, end: end
              ),
              let ys = readTrueTypeCoords(
                  pointCount: pointCount, flags: flags,
                  shortBit: 0x04, sameOrPosBit: 0x20, cursor: &cursor, end: end
              ) else {
            return nil
        }

        var segments = [CanvasPathSegment]()
        var firstPt = 0
        for lastPt in contourEnds {
            appendTrueTypeContour(first: firstPt, last: lastPt, flags: flags, xs: xs, ys: ys, into: &segments)
            firstPt = lastPt + 1
        }
        return segments
    }

    private func readTrueTypeFlags(pointCount: Int, cursor: inout Int, end: Int) -> [UInt8]? {
        var flags = [UInt8]()
        flags.reserveCapacity(pointCount)
        while flags.count < pointCount {
            guard cursor < end else { return nil }
            let f = byte(cursor); cursor += 1
            flags.append(f)
            if (f & 0x08) != 0 {
                guard cursor < end else { return nil }
                let rep = Int(byte(cursor)); cursor += 1
                for _ in 0..<min(rep, pointCount - flags.count) { flags.append(f) }
            }
        }
        return flags
    }

    private func readTrueTypeCoords(
        pointCount: Int, flags: [UInt8], shortBit: UInt8, sameOrPosBit: UInt8, cursor: inout Int, end: Int
    ) -> [Double]? {
        var coords = [Double](repeating: 0, count: pointCount)
        var acc = 0
        for idx in 0..<pointCount {
            let f = flags[idx]
            if (f & shortBit) != 0 {
                guard cursor < end else { return nil }
                let d = Int(byte(cursor)); cursor += 1
                acc += (f & sameOrPosBit) != 0 ? d : -d
            } else if (f & sameOrPosBit) == 0 {
                guard cursor + 2 <= end else { return nil }
                acc += Int(i16At(cursor)); cursor += 2
            }
            coords[idx] = Double(acc)
        }
        return coords
    }

    private func appendTrueTypeContour(
        first: Int, last: Int, flags: [UInt8], xs: [Double], ys: [Double], into out: inout [CanvasPathSegment]
    ) {
        let count = last - first + 1
        guard count >= 2 else { return }
        var pts = [(x: Double, y: Double, on: Bool)]()
        pts.reserveCapacity(count)
        for idx in first...last { pts.append((xs[idx], ys[idx], (flags[idx] & 0x01) != 0)) }

        let (startPt, startIdx): ((x: Double, y: Double), Int) = if pts[0].on {
            ((pts[0].x, pts[0].y), 1)
        } else if pts[count - 1].on {
            ((pts[count - 1].x, pts[count - 1].y), 0)
        } else {
            (((pts[count - 1].x + pts[0].x) * 0.5, (pts[count - 1].y + pts[0].y) * 0.5), 0)
        }

        out.append(.moveTo(x: startPt.x, y: startPt.y))
        var idx = startIdx
        while idx < count {
            let cur = pts[idx]
            if cur.on {
                out.append(.lineTo(x: cur.x, y: cur.y))
                idx += 1
            } else {
                let next = idx + 1 < count ? pts[idx + 1] : (x: startPt.x, y: startPt.y, on: true)
                if next.on {
                    out.append(.quadTo(cx: cur.x, cy: cur.y, x: next.x, y: next.y))
                    idx += 2
                } else {
                    out.append(.quadTo(cx: cur.x, cy: cur.y, x: (cur.x + next.x) * 0.5, y: (cur.y + next.y) * 0.5))
                    idx += 1
                }
            }
        }
        out.append(.close)
    }

    private func parseCompoundTrueTypeGlyph(start: Int, end: Int, depth: Int) -> [CanvasPathSegment]? {
        var cursor = start
        var out = [CanvasPathSegment]()

        while cursor + 4 <= end {
            let (compFlags, childGID) = (u16At(cursor), Int(u16At(cursor + 2)))
            cursor += 4

            let (dx, dy): (Double, Double)
            if (compFlags & 0x0001) != 0 {
                guard cursor + 4 <= end else { break }
                (dx, dy) = (compFlags & 0x0002) != 0
                    ? (Double(i16At(cursor)), Double(i16At(cursor + 2))) : (0, 0)
                cursor += 4
            } else {
                guard cursor + 2 <= end else { break }
                (dx, dy) = (compFlags & 0x0002) != 0
                    ? (Double(Int8(bitPattern: byte(cursor))), Double(Int8(bitPattern: byte(cursor + 1)))) : (0, 0)
                cursor += 2
            }

            guard let (m00, m01, m10, m11) = readCompoundMatrix(flags: compFlags, cursor: &cursor, end: end) else {
                break
            }
            if let childSegs = parseTrueTypeGlyph(glyphID: childGID, depth: depth + 1) {
                for seg in childSegs {
                    out.append(Self.transformSegment(seg, m00: m00, m01: m01, m10: m10, m11: m11, dx: dx, dy: dy))
                }
            }
            if (compFlags & 0x0020) == 0 { break }
        }
        return out
    }

    private func readCompoundMatrix(
        flags: UInt16, cursor: inout Int, end: Int
    ) -> (Double, Double, Double, Double)? {
        if (flags & 0x0008) != 0 {
            guard cursor + 2 <= end else { return nil }
            let s = Double(i16At(cursor)) / 16384.0; cursor += 2
            return (s, 0, 0, s)
        }
        if (flags & 0x0040) != 0 {
            guard cursor + 4 <= end else { return nil }
            let (sx, sy) = (Double(i16At(cursor)) / 16384.0, Double(i16At(cursor + 2)) / 16384.0)
            cursor += 4
            return (sx, 0, 0, sy)
        }
        if (flags & 0x0080) != 0 {
            guard cursor + 8 <= end else { return nil }
            let a = Double(i16At(cursor)) / 16384.0
            let b = Double(i16At(cursor + 2)) / 16384.0
            let c = Double(i16At(cursor + 4)) / 16384.0
            let d = Double(i16At(cursor + 6)) / 16384.0
            cursor += 8
            return (a, b, c, d)
        }
        return (1, 0, 0, 1)
    }

    private static func transformSegment(
        _ seg: CanvasPathSegment,
        m00: Double, m01: Double, m10: Double, m11: Double, dx: Double, dy: Double
    ) -> CanvasPathSegment {
        func map(_ x: Double, _ y: Double) -> (Double, Double) {
            (m00 * x + m10 * y + dx, m01 * x + m11 * y + dy)
        }
        switch seg {
        case .moveTo(let x, let y):
            let (nx, ny) = map(x, y); return .moveTo(x: nx, y: ny)
        case .lineTo(let x, let y):
            let (nx, ny) = map(x, y); return .lineTo(x: nx, y: ny)
        case .quadTo(let cx, let cy, let x, let y):
            let (ncx, ncy) = map(cx, cy); let (nx, ny) = map(x, y)
            return .quadTo(cx: ncx, cy: ncy, x: nx, y: ny)
        case .cubicTo(let c1x, let c1y, let c2x, let c2y, let x, let y):
            let (nc1x, nc1y) = map(c1x, c1y); let (nc2x, nc2y) = map(c2x, c2y); let (nx, ny) = map(x, y)
            return .cubicTo(c1x: nc1x, c1y: nc1y, c2x: nc2x, c2y: nc2y, x: nx, y: ny)
        case .close:
            return .close
        }
    }
}

private extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}
