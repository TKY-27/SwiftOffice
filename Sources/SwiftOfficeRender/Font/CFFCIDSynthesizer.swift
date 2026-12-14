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
        let (privAndSubrs, privDictSize) = buildRebuiltPrivateAndSubrs(in: raw)

        let dummyTopDict = Self.buildCIDTopDict(
            unitsPerEm: unitsPerEm, bbox: bbox, cidCount: numGlyphs,
            charsetOff: 0, fdSelectOff: 0, charStringsOff: 0, fdArrayOff: 0
        )
        let topDictIndexLen = Self.buildCFFIndex([dummyTopDict]).count
        let dummyFD0 = Self.encodeCFFInt32(393) + [12, 38]
            + Self.encodeCFFInt32(privDictSize) + Self.encodeCFFInt32(0) + [18]
        let fdArrayIndexLen = Self.buildCFFIndex([dummyFD0]).count

        let charsetOff = 4 + nameIndex.count + topDictIndexLen + stringIndex.count + gsubrBytes.count
        let fdSelectOff = charsetOff + charsetBytes.count
        let charStringsOff = fdSelectOff + fdSelectBytes.count
        let fdArrayOff = charStringsOff + charStringsBytes.count
        let privOff = fdArrayOff + fdArrayIndexLen

        let realTopDictIndex = Self.buildCFFIndex([Self.buildCIDTopDict(
            unitsPerEm: unitsPerEm, bbox: bbox, cidCount: numGlyphs,
            charsetOff: charsetOff, fdSelectOff: fdSelectOff,
            charStringsOff: charStringsOff, fdArrayOff: fdArrayOff
        )])
        let realFDArrayIndex = Self.buildCFFIndex([
            Self.encodeCFFInt32(393) + [12, 38]
                + Self.encodeCFFInt32(privDictSize) + Self.encodeCFFInt32(privOff) + [18]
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

    private static func buildCIDTopDict(
        unitsPerEm: Int,
        bbox: (xMin: Int, yMin: Int, xMax: Int, yMax: Int),
        cidCount: Int,
        charsetOff: Int,
        fdSelectOff: Int,
        charStringsOff: Int,
        fdArrayOff: Int
    ) -> [UInt8] {
        var dict: [UInt8] = []
        dict += encodeCFFInt32(391) + encodeCFFInt32(392) + encodeCFFInt32(0) + [12, 30]
        dict += encodeCFFInt32(bbox.xMin) + encodeCFFInt32(bbox.yMin)
            + encodeCFFInt32(bbox.xMax) + encodeCFFInt32(bbox.yMax) + [5]
        if unitsPerEm > 0 && unitsPerEm != 1_000 {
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

    private func buildRebuiltPrivateAndSubrs(in raw: RawSliceReader) -> (bytes: [UInt8], privSize: Int) {
        var stripped: [UInt8] = []
        if let pRange = defaultFD.privateRange {
            stripped = Self.stripSubrsOperatorFromPrivateDict(in: raw, range: pRange)
        }
        if stripped.isEmpty {
            stripped = [139, 20]
        }
        if let lsRange = defaultFD.localSubrsRawRange, lsRange.length > 0 {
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
}
