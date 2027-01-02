import Foundation
import SwiftOfficeCore

// MARK: - ISO 32000-1 Table 126 CID-Keyed (`ROS = Adobe-Identity-0`) CFF Stream Synthesis

extension CFFTable {
    /// Returns an ISO 32000-1 Table 126 compliant CID-keyed (`ROS = Adobe-Identity-0`) CFF stream.
    ///
    /// - For already CID-keyed OpenType CFF faces, returns a zero-copy `Data` slice of the `'CFF '` table.
    /// - For Name-keyed OpenType CFF (`.otf`) faces lacking Top DICT `ROS`, synthesizes a compact CID-keyed CFF
    ///   header (`ROS = Adobe-Identity-0`, `FDArray`, `FDSelect`, identity `charset`) preserving 100% of original
    ///   Global Subrs, Local Subrs, Private DICT metrics, and Type 2 CharStrings.
    package func cidKeyedCFFData(
        postScriptName: String,
        unitsPerEm: Int,
        bbox: (xMin: Int, yMin: Int, xMax: Int, yMax: Int)
    ) -> Data {
        if isCIDKeyed {
            return Data(containerData[baseIndex..<(baseIndex + tableLength)])
        }
        let raw = reader
        let cleanPS = postScriptName.isEmpty ? "EmbeddedCFFFont" : postScriptName
        let nameIndex = Self.buildCFFIndex([Array(cleanPS.utf8)])
        let stringIndex = Self.buildCFFIndex([
            Array("Adobe".utf8),
            Array("Identity".utf8),
            Array(cleanPS.utf8)
        ])
        let gsubrBytes = raw.bytes(in: globalSubrsRawRange)
        let charsetBytes: [UInt8] = if numGlyphs <= 1 {
            [0]
        } else {
            [2, 0, 1, UInt8(((numGlyphs - 2) >> 8) & 0xFF), UInt8((numGlyphs - 2) & 0xFF)]
        }
        let fdSelectBytes: [UInt8] = [
            3, 0, 1, 0, 0, 0,
            UInt8((numGlyphs >> 8) & 0xFF),
            UInt8(numGlyphs & 0xFF)
        ]
        let charStringsBytes = raw.bytes(in: charStringsRawRange)
        let (privAndSubrs, privDictSize) = buildRebuiltPrivateAndSubrs(for: defaultFD, in: raw)

        let dummyTopDict = Self.buildCIDTopDict(
            unitsPerEm: unitsPerEm, topMatrix: topFontMatrix, isSourceCID: false, bbox: bbox, cidCount: numGlyphs,
            charsetOff: 0, fdSelectOff: 0, charStringsOff: 0, fdArrayOff: 0
        )
        let topDictIndexLen = Self.buildCFFIndex([dummyTopDict]).count
        let dummyFD0 = Self.buildFontDictEntry(nameSID: 393, fontMatrix: nil, privSize: privDictSize, privOff: 0)
        let fdArrayIndexLen = Self.buildCFFIndex([dummyFD0]).count

        let charsetOff = 4 + nameIndex.count + topDictIndexLen + stringIndex.count + gsubrBytes.count
        let fdSelectOff = charsetOff + charsetBytes.count
        let charStringsOff = fdSelectOff + fdSelectBytes.count
        let fdArrayOff = charStringsOff + charStringsBytes.count
        let privOff = fdArrayOff + fdArrayIndexLen

        let realTopDictIndex = Self.buildCFFIndex([Self.buildCIDTopDict(
            unitsPerEm: unitsPerEm, topMatrix: topFontMatrix, isSourceCID: false, bbox: bbox, cidCount: numGlyphs,
            charsetOff: charsetOff, fdSelectOff: fdSelectOff,
            charStringsOff: charStringsOff, fdArrayOff: fdArrayOff
        )])
        let realFDArrayIndex = Self.buildCFFIndex([
            Self.buildFontDictEntry(nameSID: 393, fontMatrix: nil, privSize: privDictSize, privOff: privOff)
        ])

        var out = Data()
        out.reserveCapacity(privOff + privAndSubrs.count)
        out.append(contentsOf: [1, 0, 4, 4])
        out.append(contentsOf: nameIndex)
        out.append(contentsOf: realTopDictIndex)
        out.append(contentsOf: stringIndex)
        out.append(contentsOf: gsubrBytes)
        out.append(contentsOf: charsetBytes)
        out.append(contentsOf: fdSelectBytes)
        out.append(contentsOf: charStringsBytes)
        out.append(contentsOf: realFDArrayIndex)
        out.append(contentsOf: privAndSubrs)
        return out
    }

    /// Builds a self-contained subset CID-keyed (`ROS = Adobe-Identity-0`) CFF stream where subset GIDs / CIDs
    /// `1...orderedOriginalGIDs.count` map 1-to-1 to `orderedOriginalGIDs` (preserving duplicate GIDs when distinct
    /// Unicode sequences share an outline) and GID `0` is `.notdef`.
    package func subsetCIDKeyedCFFData(
        orderedOriginalGIDs: [UInt16],
        postScriptName: String,
        unitsPerEm: Int,
        bbox: (xMin: Int, yMin: Int, xMax: Int, yMax: Int)
    ) -> Data {
        subsetCIDStream(
            orderedOriginalGIDs: orderedOriginalGIDs, cids: nil, postScriptName: postScriptName, unitsPerEm: unitsPerEm, bbox: bbox
        )
    }

    /// Keeping the source CIDs in the charset lets the same page stream use either a subset or the full font.
    func subsetCIDStream(
        orderedOriginalGIDs: [UInt16], cids: [UInt16]?, postScriptName: String, unitsPerEm: Int,
        bbox: (xMin: Int, yMin: Int, xMax: Int, yMax: Int)
    ) -> Data {
        let raw = reader
        let cleanPS = postScriptName.isEmpty ? "EmbeddedCFFFont" : postScriptName
        let subsetGIDs: [Int] = [0] + orderedOriginalGIDs.map {
            let g = Int($0)
            return (g >= 0 && g < charStrings.count) ? g : 0
        }
        let subsetCount = subsetGIDs.count
        let csEntries = subsetGIDs.map { raw.bytes(in: charStrings[$0]) }
        let charStringsBytes = Self.buildCFFIndex(csEntries)
        let charsetBytes: [UInt8]
        if let cids {
            assert(cids.count == orderedOriginalGIDs.count)
            charsetBytes = [0] + cids.flatMap { [UInt8($0 >> 8), UInt8(truncatingIfNeeded: $0)] }
        } else if subsetCount > 1 {
            charsetBytes = [2, 0, 1, UInt8(((subsetCount - 2) >> 8) & 0xFF), UInt8((subsetCount - 2) & 0xFF)]
        } else {
            charsetBytes = [0]
        }
        let resolvedFDs = resolveSubsetFDs(forOriginalGIDs: subsetGIDs, in: raw)
        let fdSelectBytes: [UInt8] = [0] + resolvedFDs.glyphFDIndices
        return assembleSubsetCIDStream(
            cleanPS: cleanPS, unitsPerEm: unitsPerEm, bbox: bbox, cidCount: cids?.last.map { Int($0) + 1 } ?? subsetCount,
            gsubrBytes: raw.bytes(in: globalSubrsRawRange), charsetBytes: charsetBytes,
            fdSelectBytes: fdSelectBytes, charStringsBytes: charStringsBytes,
            usedFDs: resolvedFDs.fdInfos, raw: raw
        )
    }

    private static func encodeCFFInt32(_ val: Int) -> [UInt8] {
        let u = UInt32(bitPattern: Int32(clamping: val))
        return [
            29,
            UInt8((u >> 24) & 0xFF),
            UInt8((u >> 16) & 0xFF),
            UInt8((u >> 8) & 0xFF),
            UInt8(u & 0xFF)
        ]
    }

    private static func encodeCFFBCDReal(_ value: Double) -> [UInt8] {
        let formatted = String(format: "%.8g", value)
        var nibbles: [UInt8] = []
        let utf8 = Array(formatted.utf8)
        var idx = 0
        while idx < utf8.count {
            let ch = utf8[idx]
            if ch >= 0x30 && ch <= 0x39 {
                nibbles.append(ch - 0x30)
            } else if ch == 0x2E {
                nibbles.append(0x0A)
            } else if ch == 0x2D {
                nibbles.append(0x0E)
            } else if ch == 0x65 || ch == 0x45 {
                if idx + 1 < utf8.count && utf8[idx + 1] == 0x2D {
                    nibbles.append(0x0C)
                    idx += 1
                } else {
                    if idx + 1 < utf8.count && utf8[idx + 1] == 0x2B { idx += 1 }
                    nibbles.append(0x0B)
                }
            }
            idx += 1
        }
        nibbles.append(0x0F)
        if nibbles.count % 2 != 0 { nibbles.append(0x0F) }
        var out: [UInt8] = [30]
        var k = 0
        while k < nibbles.count {
            out.append((nibbles[k] << 4) | nibbles[k + 1])
            k += 2
        }
        return out
    }

    private static func buildCFFIndex(_ entries: [[UInt8]]) -> [UInt8] {
        guard !entries.isEmpty else { return [0, 0] }
        let totalPayload = entries.reduce(0) { $0 + $1.count }
        let offSize: UInt8 = (totalPayload + 1) <= 0xFF ? 1 : ((totalPayload + 1) <= 0xFFFF ? 2 : 4)
        var out: [UInt8] = [
            UInt8((entries.count >> 8) & 0xFF),
            UInt8(entries.count & 0xFF),
            offSize
        ]
        var cur = 1
        func appendOff(_ v: Int) {
            for shift in stride(from: (Int(offSize) - 1) * 8, through: 0, by: -8) {
                out.append(UInt8((v >> shift) & 0xFF))
            }
        }
        appendOff(cur)
        for item in entries {
            cur += item.count
            appendOff(cur)
        }
        for item in entries {
            out.append(contentsOf: item)
        }
        return out
    }

    private func resolveSubsetFDs(
        forOriginalGIDs gids: [Int], in raw: RawSliceReader
    ) -> (fdInfos: [FontDictInfo], glyphFDIndices: [UInt8]) {
        guard !fdInfos.isEmpty, fdSelectOffset > 0, fdSelectOffset < raw.count else {
            return ([defaultFD], [UInt8](repeating: 0, count: gids.count))
        }
        var usedFDs: [FontDictInfo] = []
        var remapped: [Int: UInt8] = [:]
        var outIndices = [UInt8]()
        outIndices.reserveCapacity(gids.count)
        for gid in gids {
            let rawFD = lookupFDIndex(forGID: gid, in: raw) ?? 0
            let clamped = (rawFD >= 0 && rawFD < fdInfos.count) ? rawFD : 0
            if let existing = remapped[clamped] {
                outIndices.append(existing)
            } else {
                let assigned = UInt8(clamping: usedFDs.count)
                usedFDs.append(fdInfos[clamped])
                remapped[clamped] = assigned
                outIndices.append(assigned)
            }
        }
        return (usedFDs.isEmpty ? [defaultFD] : usedFDs, outIndices)
    }

    private func assembleSubsetCIDStream(
        cleanPS: String, unitsPerEm: Int, bbox: (xMin: Int, yMin: Int, xMax: Int, yMax: Int),
        cidCount: Int, gsubrBytes: [UInt8], charsetBytes: [UInt8], fdSelectBytes: [UInt8],
        charStringsBytes: [UInt8], usedFDs: [FontDictInfo], raw: RawSliceReader
    ) -> Data {
        let nameIndex = Self.buildCFFIndex([Array(cleanPS.utf8)])
        let stringIndex = Self.buildCFFIndex([
            Array("Adobe".utf8), Array("Identity".utf8), Array(cleanPS.utf8)
        ])
        let privBlocks = usedFDs.map { buildRebuiltPrivateAndSubrs(for: $0, in: raw) }
        let dummyTopDict = Self.buildCIDTopDict(
            unitsPerEm: unitsPerEm, topMatrix: topFontMatrix, isSourceCID: isCIDKeyed,
            bbox: bbox, cidCount: cidCount,
            charsetOff: 0, fdSelectOff: 0, charStringsOff: 0, fdArrayOff: 0
        )
        let topDictIndexLen = Self.buildCFFIndex([dummyTopDict]).count
        let dummyFDs = zip(usedFDs, privBlocks).map { fd, block in
            Self.buildFontDictEntry(
                nameSID: 393, fontMatrix: isCIDKeyed ? fd.fontMatrix : nil,
                privSize: block.privSize, privOff: 0
            )
        }
        let fdArrayIndexLen = Self.buildCFFIndex(dummyFDs).count
        let charsetOff = 4 + nameIndex.count + topDictIndexLen + stringIndex.count + gsubrBytes.count
        let fdSelectOff = charsetOff + charsetBytes.count
        let charStringsOff = fdSelectOff + fdSelectBytes.count
        let fdArrayOff = charStringsOff + charStringsBytes.count
        var curPrivOff = fdArrayOff + fdArrayIndexLen
        var realFDEntries: [[UInt8]] = []
        for (fd, block) in zip(usedFDs, privBlocks) {
            realFDEntries.append(Self.buildFontDictEntry(
                nameSID: 393, fontMatrix: isCIDKeyed ? fd.fontMatrix : nil,
                privSize: block.privSize, privOff: curPrivOff
            ))
            curPrivOff += block.bytes.count
        }
        let realTopDictIndex = Self.buildCFFIndex([Self.buildCIDTopDict(
            unitsPerEm: unitsPerEm, topMatrix: topFontMatrix, isSourceCID: isCIDKeyed,
            bbox: bbox, cidCount: cidCount, charsetOff: charsetOff, fdSelectOff: fdSelectOff,
            charStringsOff: charStringsOff, fdArrayOff: fdArrayOff
        )])
        let realFDArrayIndex = Self.buildCFFIndex(realFDEntries)
        var out = Data()
        out.reserveCapacity(curPrivOff)
        out.append(contentsOf: [1, 0, 4, 4])
        out.append(contentsOf: nameIndex)
        out.append(contentsOf: realTopDictIndex)
        out.append(contentsOf: stringIndex)
        out.append(contentsOf: gsubrBytes)
        out.append(contentsOf: charsetBytes)
        out.append(contentsOf: fdSelectBytes)
        out.append(contentsOf: charStringsBytes)
        out.append(contentsOf: realFDArrayIndex)
        for block in privBlocks { out.append(contentsOf: block.bytes) }
        return out
    }

    private static func buildFontDictEntry(
        nameSID: Int, fontMatrix: [Double]?, privSize: Int, privOff: Int
    ) -> [UInt8] {
        var entry = encodeCFFInt32(nameSID) + [12, 38]
        if let mat = fontMatrix, mat.count == 6 {
            entry += encodeFontMatrix(mat)
        }
        entry += encodeCFFInt32(privSize) + encodeCFFInt32(privOff) + [18]
        return entry
    }

    private static func encodeFontMatrix(_ mat: [Double]) -> [UInt8] {
        var bytes: [UInt8] = []
        for val in mat { bytes += encodeCFFBCDReal(val) }
        bytes += [12, 7]
        return bytes
    }

    private static func buildCIDTopDict(
        unitsPerEm: Int,
        topMatrix: [Double]?,
        isSourceCID: Bool,
        bbox: (xMin: Int, yMin: Int, xMax: Int, yMax: Int),
        cidCount: Int,
        charsetOff: Int,
        fdSelectOff: Int,
        charStringsOff: Int,
        fdArrayOff: Int
    ) -> [UInt8] {
        var dict: [UInt8] = []
        let rosOperator: [UInt8] = [12, 30], fontBBoxOperator: [UInt8] = [5]
        dict += encodeCFFInt32(391)
        dict += encodeCFFInt32(392)
        dict += encodeCFFInt32(0)
        dict += rosOperator
        dict += encodeCFFInt32(bbox.xMin)
        dict += encodeCFFInt32(bbox.yMin)
        dict += encodeCFFInt32(bbox.xMax)
        dict += encodeCFFInt32(bbox.yMax)
        dict += fontBBoxOperator
        if let mat = topMatrix, mat.count == 6 {
            dict += encodeFontMatrix(mat)
        } else if !isSourceCID && unitsPerEm > 0 && unitsPerEm != 1_000 {
            let inv = encodeCFFBCDReal(1.0 / Double(unitsPerEm))
            dict += inv + [139, 139] + inv + [139, 139, 12, 7]
        }
        dict += encodeCFFInt32(cidCount) + [12, 34]
        dict += encodeCFFInt32(charsetOff) + [15]
        dict += encodeCFFInt32(fdSelectOff) + [12, 37]
        dict += encodeCFFInt32(charStringsOff) + [17]
        dict += encodeCFFInt32(fdArrayOff) + [12, 36]
        return dict
    }

    private func buildRebuiltPrivateAndSubrs(
        for fd: FontDictInfo, in raw: RawSliceReader
    ) -> (bytes: [UInt8], privSize: Int) {
        var stripped: [UInt8] = []
        if let pRange = fd.privateRange {
            stripped = Self.stripSubrsOperatorFromPrivateDict(in: raw, range: pRange)
        }
        if stripped.isEmpty {
            stripped = [139, 20]
        }
        if let lsRange = fd.localSubrsRawRange, lsRange.length > 0 {
            let privSize = stripped.count + 6
            let privWithSubrsOp = stripped + Self.encodeCFFInt32(privSize) + [19]
            return (privWithSubrsOp + raw.bytes(in: lsRange), privSize)
        }
        return (stripped, stripped.count)
    }

    private static func stripSubrsOperatorFromPrivateDict(in raw: RawSliceReader, range: ByteRange) -> [UInt8] {
        var kept: [UInt8] = []
        var pendingOperandBytes: [UInt8] = []
        var pos = range.start
        let end = min(raw.count, range.end)
        while pos < end {
            let opStart = pos
            let b0 = raw[pos]
            pos += 1
            if b0 <= 21 {
                var opCode = Int(b0)
                if b0 == 12 {
                    guard pos < end else { break }
                    opCode = 1_200 + Int(raw[pos])
                    pos += 1
                }
                if opCode != 19 {
                    kept.append(contentsOf: pendingOperandBytes)
                    for k in opStart..<pos { kept.append(raw[k]) }
                }
                pendingOperandBytes.removeAll(keepingCapacity: true)
            } else if decodeDictNumber(firstByte: b0, in: raw, pos: &pos, end: end) != nil {
                for k in opStart..<pos { pendingOperandBytes.append(raw[k]) }
            } else {
                break
            }
        }
        return kept
    }

    func glyphIDForStandardEncoding(_ code: Int) -> UInt16? {
        guard (0...255).contains(code), let targetSID = Self.standardEncodingSID(for: code) else {
            return nil
        }
        if charsetOffset == 0 {
            let gid = Int(targetSID)
            return (gid > 0 && gid < numGlyphs) ? UInt16(gid) : nil
        }
        guard charsetOffset > 2, charsetOffset < tableLength else { return nil }
        let raw = reader
        for gid in 1..<numGlyphs where lookupCharsetCID(forGID: gid, in: raw) == targetSID {
            return UInt16(clamping: gid)
        }
        return nil
    }

    private static let highStandardEncodingToSID: [Int: UInt16] = [
        0xB1: 111, 0xB2: 112, 0xB3: 113, 0xB4: 114,
        0xB6: 115, 0xB7: 116, 0xB8: 117, 0xB9: 118, 0xBA: 119, 0xBB: 120, 0xBC: 121, 0xBD: 122, 0xBF: 123,
        0xC1: 124, 0xC2: 125, 0xC3: 126, 0xC4: 127, 0xC5: 128, 0xC6: 129, 0xC7: 130, 0xC8: 131,
        0xCA: 132, 0xCB: 133, 0xCD: 134, 0xCE: 135, 0xCF: 136, 0xD0: 137,
        0xE1: 138, 0xE3: 139, 0xE8: 140, 0xE9: 141, 0xEA: 142, 0xEB: 143,
        0xF1: 144, 0xF5: 145, 0xF8: 146, 0xF9: 147, 0xFA: 148, 0xFB: 149
    ]

    private static func standardEncodingSID(for code: Int) -> UInt16? {
        if (0x20...0x7E).contains(code) {
            return UInt16(code - 31)
        }
        if (0xA1...0xAF).contains(code) {
            return UInt16(96 + (code - 0xA1))
        }
        return highStandardEncodingToSID[code]
    }

    static func translateSegment(_ seg: CanvasPathSegment, dx: Double, dy: Double) -> CanvasPathSegment {
        switch seg {
        case .moveTo(let x, let y):
            return .moveTo(x: x + dx, y: y + dy)
        case .lineTo(let x, let y):
            return .lineTo(x: x + dx, y: y + dy)
        case .quadTo(let cx, let cy, let x, let y):
            return .quadTo(cx: cx + dx, cy: cy + dy, x: x + dx, y: y + dy)
        case .cubicTo(let c1x, let c1y, let c2x, let c2y, let x, let y):
            return .cubicTo(c1x: c1x + dx, c1y: c1y + dy, c2x: c2x + dx, c2y: c2y + dy, x: x + dx, y: y + dy)
        case .close:
            return .close
        }
    }
}
