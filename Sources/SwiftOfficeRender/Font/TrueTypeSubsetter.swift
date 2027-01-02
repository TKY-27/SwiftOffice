import Foundation

/// Retain-GID TrueType subsetting for PDF `/CIDFontType2` `/FontFile2` embedding.
///
/// Glyph IDs are kept identical to the source font: unused glyphs become zero-length `glyf`
/// entries, so the existing `/CIDToGIDMap`, `/W` widths and `/ToUnicode` CMap stay valid. Keep
/// `cmap` alongside the PDF rasterization tables so SFNT readers can reopen the subset.
enum TrueTypeSubsetter {
    static let pdfTableTags: Set<UInt32> = Set(
        ["cmap", "cvt ", "fpgm", "glyf", "head", "hhea", "hmtx", "loca", "maxp", "prep"].map(tagValue)
    )
    private static let glyfTag = tagValue("glyf")
    private static let locaTag = tagValue("loca")
    private static let headTag = tagValue("head")
    private static let hheaTag = tagValue("hhea")
    private static let hmtxTag = tagValue("hmtx")
    private static let headIndexToLocFormatOffset = 50
    private static let maxShortLocaGlyfLength = 0x1_FFFE

    /// Subset font bytes, or `nil` when the source tables are missing or malformed.
    static func subset(tables: [UInt32: Data], numGlyphs: Int, usedGlyphIDs: Set<UInt16>) -> Data? {
        guard numGlyphs > 0,
              let maxp = tables[tagValue("maxp")], maxp.count >= 6, Int(SFNTFontFace.u16BE(maxp, 4)) == numGlyphs,
              let glyf = tables[glyfTag].map([UInt8].init),
              let loca = tables[locaTag].map([UInt8].init),
              var head = tables[headTag].map([UInt8].init),
              head.count >= 54,
              let hhea = tables[hheaTag].map([UInt8].init),
              hhea.count >= 36,
              let hmtx = tables[hmtxTag] else { return nil }
        let longMetricCount = Int(readU16(hhea, 34))
        guard longMetricCount >= 1, longMetricCount <= numGlyphs,
              hmtx.count >= longMetricCount * 4 + (numGlyphs - longMetricCount) * 2 else {
            return nil
        }
        let locaFormat = Int(readI16(head, headIndexToLocFormatOffset))
        guard let offsets = readLoca(loca, format: locaFormat, numGlyphs: numGlyphs, glyfLength: glyf.count) else {
            return nil
        }
        let seeds = usedGlyphIDs.map(Int.init).filter { $0 < numGlyphs } + [0]
        guard let retained = glyphClosure(seeds: seeds, glyf: glyf, offsets: offsets) else {
            return nil
        }
        let rebuilt = rebuildGlyfAndLoca(glyf: glyf, offsets: offsets, retained: retained)
        head[headIndexToLocFormatOffset] = 0
        head[headIndexToLocFormatOffset + 1] = UInt8(rebuilt.locaFormat)

        var out: [(UInt32, Data)] = []
        for (tag, bytes) in tables where pdfTableTags.contains(tag) {
            switch tag {
            case glyfTag: out.append((tag, Data(rebuilt.glyf)))
            case locaTag: out.append((tag, Data(rebuilt.loca)))
            case headTag: out.append((tag, Data(head)))
            case hmtxTag: out.append((tag, zeroingUnusedMetrics(bytes, tables: tables, retained: retained)))
            default: out.append((tag, bytes))
            }
        }
        let subset = assembleSFNT(tables: out)
        guard SFNTFontFace.parseFaces(from: subset).first != nil else { return nil }
        return subset
    }

    // MARK: Glyph closure

    /// Seeds plus every glyph referenced (transitively) by a composite glyph, or `nil` if a retained
    /// glyph slice is truncated or malformed.
    static func glyphClosure(seeds: [Int], glyf: [UInt8], offsets: [Int]) -> Set<Int>? {
        var retained = Set<Int>()
        var stack = seeds
        while let gid = stack.popLast() {
            guard retained.insert(gid).inserted else { continue }
            let start = offsets[gid], end = offsets[gid + 1]
            guard let components = componentGlyphIDs(glyf: glyf, start: start, end: end) else {
                return nil
            }
            for component in components where !retained.contains(component) {
                guard component < offsets.count - 1 else { return nil }
                stack.append(component)
            }
        }
        return retained
    }

    /// Component glyph IDs of a composite glyph (`numberOfContours < 0`), walking
    /// `MORE_COMPONENTS` (0x0020) records and checking trailing instructions (`0x0100`);
    /// empty for empty/simple glyphs, or `nil` when truncated.
    static func componentGlyphIDs(glyf: [UInt8], start: Int, end: Int) -> [Int]? {
        if end == start { return [] }
        guard end - start >= 10 else { return nil }
        guard readI16(glyf, start) < 0 else { return [] }
        var components: [Int] = []
        var cursor = start + 10
        var hasInstructions = false
        while true {
            guard cursor + 4 <= end else { return nil }
            let flags = readU16(glyf, cursor)
            components.append(Int(readU16(glyf, cursor + 2)))
            var step = 4 + ((flags & 0x0001) != 0 ? 4 : 2)
            if (flags & 0x0008) != 0 {
                step += 2
            } else if (flags & 0x0040) != 0 {
                step += 4
            } else if (flags & 0x0080) != 0 {
                step += 8
            }
            guard cursor + step <= end else { return nil }
            cursor += step
            if (flags & 0x0100) != 0 { hasInstructions = true }
            if (flags & 0x0020) == 0 { break }
        }
        if hasInstructions {
            guard cursor + 2 <= end else { return nil }
            let instrLen = Int(readU16(glyf, cursor))
            guard cursor + 2 + instrLen <= end else { return nil }
        }
        return components
    }

    // MARK: Glyf / loca

    static func readLoca(_ loca: [UInt8], format: Int, numGlyphs: Int, glyfLength: Int) -> [Int]? {
        guard format == 0 || format == 1 else { return nil }
        let entrySize = format == 0 ? 2 : 4
        guard loca.count >= (numGlyphs + 1) * entrySize else { return nil }
        var offsets: [Int] = []
        offsets.reserveCapacity(numGlyphs + 1)
        for index in 0...numGlyphs {
            let offset: Int = format == 0
                ? Int(readU16(loca, index * 2)) * 2
                : Int(clamping: readU32(loca, index * 4))
            if let previous = offsets.last, offset < previous { return nil }
            guard offset <= glyfLength else { return nil }
            offsets.append(offset)
        }
        return offsets
    }

    static func rebuildGlyfAndLoca(
        glyf: [UInt8],
        offsets: [Int],
        retained: Set<Int>
    ) -> (glyf: [UInt8], loca: [UInt8], locaFormat: Int16) {
        let numGlyphs = offsets.count - 1
        var newGlyf: [UInt8] = []
        var newOffsets: [Int] = []
        newOffsets.reserveCapacity(numGlyphs + 1)
        for gid in 0..<numGlyphs {
            newOffsets.append(newGlyf.count)
            let start = offsets[gid], end = offsets[gid + 1]
            guard retained.contains(gid), end > start else { continue }
            newGlyf.append(contentsOf: glyf[start..<end])
        }
        newOffsets.append(newGlyf.count)

        // Preserve each slice exactly. Extra padding can turn a truncated glyph into a different outline.
        let useShort = newGlyf.count <= maxShortLocaGlyfLength && newOffsets.allSatisfy { $0.isMultiple(of: 2) }
        var loca: [UInt8] = []
        loca.reserveCapacity(newOffsets.count * (useShort ? 2 : 4))
        for offset in newOffsets {
            if useShort {
                appendU16(UInt16(offset / 2), to: &loca)
            } else {
                appendU32(UInt32(offset), to: &loca)
            }
        }
        return (newGlyf, loca, useShort ? 0 : 1)
    }

    /// Zeroes `hmtx` entries of dropped glyphs so the table (often the largest one left in a CJK
    /// subset) deflates to almost nothing; PDF positions glyphs from `/W`, not `hmtx`.
    static func zeroingUnusedMetrics(_ hmtx: Data, tables: [UInt32: Data], retained: Set<Int>) -> Data {
        guard let hhea = tables[hheaTag].map([UInt8].init), hhea.count >= 36 else { return hmtx }
        let longMetricCount = Int(readU16(hhea, 34))
        var bytes = [UInt8](hmtx)
        var gid = 0, offset = 0
        while offset < bytes.count {
            let entrySize = gid < longMetricCount ? 4 : 2
            guard offset + entrySize <= bytes.count else { break }
            // The last long metric's advance is shared by every trailing glyph, so it always stays.
            if !retained.contains(gid) && gid != longMetricCount - 1 {
                for index in offset..<(offset + entrySize) { bytes[index] = 0 }
            }
            offset += entrySize
            gid += 1
        }
        return Data(bytes)
    }

    // MARK: SFNT assembly

    /// SFNT bytes with a sorted table directory, 4-byte padded tables, per-table checksums, and
    /// `head.checkSumAdjustment = 0xB1B0AFBA - sum(font)`.
    static func assembleSFNT(tables: [(tag: UInt32, data: Data)]) -> Data {
        let sorted = tables.sorted { $0.tag < $1.tag }
        let numTables = sorted.count
        var entrySelector = 0, searchRange = 16
        while searchRange * 2 <= numTables * 16 {
            searchRange *= 2
            entrySelector += 1
        }
        var directory: [UInt8] = []
        appendU32(0x0001_0000, to: &directory)
        appendU16(UInt16(numTables), to: &directory)
        appendU16(UInt16(searchRange), to: &directory)
        appendU16(UInt16(entrySelector), to: &directory)
        appendU16(UInt16(max(0, numTables * 16 - searchRange)), to: &directory)

        let directoryLength = 12 + numTables * 16
        var payload = Data()
        var payloadSum: UInt32 = 0
        var headAdjustmentOffset: Int?
        for (tag, bytes) in sorted {
            let offset = directoryLength + payload.count
            var chunk = Data(bytes)
            chunk.append(contentsOf: [UInt8](repeating: 0, count: (4 - bytes.count % 4) % 4))
            if tag == headTag, chunk.count >= 12 {
                chunk.replaceSubrange((chunk.startIndex + 8)..<(chunk.startIndex + 12), with: [0, 0, 0, 0])
                headAdjustmentOffset = offset + 8
            }
            let checksum = SFNTFontFace.computeOpenTypeChecksum(chunk)
            payloadSum &+= checksum
            payload.append(chunk)
            appendU32(tag, to: &directory)
            appendU32(checksum, to: &directory)
            appendU32(UInt32(offset), to: &directory)
            appendU32(UInt32(bytes.count), to: &directory)
        }

        var out = Data(directory)
        let totalSum = SFNTFontFace.computeOpenTypeChecksum(out) &+ payloadSum
        out.append(payload)
        if let position = headAdjustmentOffset {
            let adjustment = 0xB1B0_AFBA &- totalSum
            var bytes: [UInt8] = []
            appendU32(adjustment, to: &bytes)
            out.replaceSubrange(position..<(position + 4), with: bytes)
        }
        return out
    }

    // MARK: Byte helpers

    static func tagValue(_ tag: String) -> UInt32 {
        tag.utf8.reduce(UInt32(0)) { (acc: UInt32, byte: UInt8) -> UInt32 in (acc << 8) | UInt32(byte) }
    }

    private static func readU16(_ bytes: [UInt8], _ offset: Int) -> UInt16 {
        (UInt16(bytes[offset]) << 8) | UInt16(bytes[offset + 1])
    }

    private static func readI16(_ bytes: [UInt8], _ offset: Int) -> Int16 {
        Int16(bitPattern: readU16(bytes, offset))
    }

    private static func readU32(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
        (UInt32(readU16(bytes, offset)) << 16) | UInt32(readU16(bytes, offset + 2))
    }

    private static func appendU16(_ value: UInt16, to out: inout [UInt8]) {
        out.append(UInt8(value >> 8))
        out.append(UInt8(value & 0xFF))
    }

    private static func appendU32(_ value: UInt32, to out: inout [UInt8]) {
        appendU16(UInt16(value >> 16), to: &out)
        appendU16(UInt16(value & 0xFFFF), to: &out)
    }
}

extension SFNTFontFace {
    /// Retain-GID TrueType subset containing `.notdef`, `usedGlyphIDs`, and their composite
    /// components; `nil` for CFF faces, `OS/2.fsType` no-subsetting faces, or malformed `glyf`/`loca`.
    package func subsetTrueTypeData(usedGlyphIDs: Set<UInt16>) -> Data? {
        guard hasTrueTypeOutlines, !hasCFF, allowsSubsetting else { return nil }
        var selected: [UInt32: Data] = [:]
        for tag in tableTags where TrueTypeSubsetter.pdfTableTags.contains(tag) {
            selected[tag] = tableData(tag)
        }
        return TrueTypeSubsetter.subset(tables: selected, numGlyphs: numGlyphs, usedGlyphIDs: usedGlyphIDs)
    }
}
