import Foundation
import SwiftOfficeCore

enum JPEGDecoderEngine {
    struct HuffmanDecoderTable {
        var fastSym = [UInt8](repeating: 0, count: 256)
        var fastLen = [UInt8](repeating: 0, count: 256)
        var maxCode = [Int](repeating: -1, count: 17)
        var valOffset = [Int](repeating: 0, count: 17)
        var values: [UInt8]

        init(bits: [UInt8], values: [UInt8]) throws(OfficeError) {
            self.values = values
            var (code, valIdx) = (0, 0)
            for len in 1...16 {
                let cnt = Int(bits[len - 1])
                // ITU-T.81 Kraft inequality guard: assigned codes at depth `len` cannot exceed 2^len.
                guard cnt >= 0, code + cnt <= (1 << len), valIdx + cnt <= values.count else {
                    throw .unsupportedMediaFormat("Malformed JPEG DHT violates ITU-T.81 Kraft inequality")
                }
                if cnt == 0 {
                    maxCode[len] = -1
                } else {
                    valOffset[len] = valIdx - code
                    for _ in 0..<cnt {
                        if len <= 8 {
                            let shift = 8 - len
                            let (base, sym) = (code << shift, values[valIdx])
                            for fill in 0..<(1 << shift) {
                                let fastIdx = base + fill
                                guard fastIdx >= 0, fastIdx < 256 else {
                                    throw .unsupportedMediaFormat("JPEG DHT fast lookup index overflow")
                                }
                                fastSym[fastIdx] = sym
                                fastLen[fastIdx] = UInt8(len)
                            }
                        }
                        code += 1
                        valIdx += 1
                    }
                    maxCode[len] = code - 1
                }
                code <<= 1
            }
        }
    }

    struct ComponentSpec {
        let id: UInt8
        let hSamp: Int
        let vSamp: Int
        let quantId: Int
        var strideBlocksX: Int = 0
        var strideBlocksY: Int = 0
        var sampledWidth: Int = 0
        var sampledHeight: Int = 0
        var coeffs: [Int16] = []
    }

    struct EntropyReader {
        let bytes: [UInt8]
        var pos: Int
        var bitBuf: UInt64 = 0
        var bitCount: Int = 0
        var hitMarker: UInt8 = 0

        mutating func resetForRestart() {
            bitBuf = 0
            bitCount = 0
            if hitMarker >= 0xD0 && hitMarker <= 0xD7 {
                hitMarker = 0
                return
            }
            guard pos + 1 < bytes.count, bytes[pos] == 0xFF else { return }
            var mPos = pos + 1
            while mPos < bytes.count && bytes[mPos] == 0xFF { mPos += 1 }
            if mPos < bytes.count && bytes[mPos] >= 0xD0 && bytes[mPos] <= 0xD7 { pos = mPos + 1 }
        }

        @inline(__always)
        private mutating func refill(minBits: Int) {
            while bitCount < minBits {
                if hitMarker != 0 || pos >= bytes.count {
                    bitBuf <<= 8
                    bitCount += 8
                    continue
                }
                let byte = bytes[pos]
                pos += 1
                if byte != 0xFF {
                    bitBuf = (bitBuf << 8) | UInt64(byte)
                } else {
                    consumeMarkerByte()
                }
                bitCount += 8
            }
        }

        private mutating func consumeMarkerByte() {
            while pos < bytes.count && bytes[pos] == 0xFF { pos += 1 }
            if pos >= bytes.count {
                hitMarker = 0xD9
                bitBuf <<= 8
            } else if bytes[pos] == 0x00 {
                pos += 1
                bitBuf = (bitBuf << 8) | 0xFF
            } else {
                let next = bytes[pos]
                pos += (next >= 0xD0 && next <= 0xD7) ? 1 : -1
                hitMarker = next
                bitBuf <<= 8
            }
        }

        @inline(__always)
        mutating func readBits(_ count: Int) -> Int {
            guard count > 0 else { return 0 }
            refill(minBits: count)
            bitCount -= count
            return Int((bitBuf >> UInt64(bitCount)) & ((UInt64(1) << UInt64(count)) - 1))
        }

        @inline(__always)
        mutating func receiveSigned(_ count: Int) -> Int {
            guard count > 0 else { return 0 }
            let raw = readBits(count)
            return raw < (1 << (count - 1)) ? (raw - ((1 << count) - 1)) : raw
        }

        @inline(__always)
        mutating func decodeSymbol(_ table: HuffmanDecoderTable) throws(OfficeError) -> UInt8 {
            refill(minBits: 16)
            let peek8 = Int((bitBuf >> UInt64(bitCount - 8)) & 0xFF)
            let fastLen = Int(table.fastLen[peek8])
            if fastLen > 0 {
                bitCount -= fastLen
                return table.fastSym[peek8]
            }
            let peek16 = Int((bitBuf >> UInt64(bitCount - 16)) & 0xFFFF)
            for len in 9...16 {
                let code = peek16 >> (16 - len)
                if code <= table.maxCode[len] {
                    bitCount -= len
                    let idx = code + table.valOffset[len]
                    guard idx >= 0, idx < table.values.count else {
                        throw .unsupportedMediaFormat("Invalid JPEG Huffman symbol index")
                    }
                    return table.values[idx]
                }
            }
            throw .unsupportedMediaFormat("Corrupted JPEG Huffman bitstream")
        }
    }

    struct FrameContext {
        var quantTables = [[Int]?](repeating: nil, count: 4)
        var dcTables = [HuffmanDecoderTable?](repeating: nil, count: 4)
        var acTables = [HuffmanDecoderTable?](repeating: nil, count: 4)
        var width = 0
        var height = 0
        var maxH = 1
        var maxV = 1
        var mcuCols = 0
        var mcuRows = 0
        var isProgressive = false
        var hasSOF = false
        var restartInterval = 0
        var dpiX = 72.0
        var dpiY = 72.0
        var hasJFIFDensity = false
        var exifOrientation = 1
        var adobeTransform: UInt8?
        var components = [ComponentSpec]()
    }

    struct ScanBand {
        let isProgressive: Bool
        let ss: Int
        let se: Int
        let ah: Int
        let al: Int
    }

    static func decode(_ bytes: [UInt8], limits: SecurityLimits) throws(OfficeError) -> JPEGCodec.DecodedRGBAImage {
        guard bytes.count >= 4, bytes[0] == 0xFF, bytes[1] == 0xD8 else {
            throw .unsupportedMediaFormat("Invalid JPEG SOI header")
        }
        var ctx = FrameContext()
        var (pos, markerCount, scanCount) = (2, 0, 0)

        while let marker = try nextMarker(in: bytes, pos: &pos, markerCount: &markerCount) {
            if marker == 0xD9 { break }
            if isStandaloneMarker(marker) { continue }
            guard pos + 2 <= bytes.count else { throw .unsupportedMediaFormat("Truncated JPEG marker length") }
            let segLen = (Int(bytes[pos]) << 8) | Int(bytes[pos + 1])
            guard segLen >= 2, pos + segLen <= bytes.count else {
                throw .unsupportedMediaFormat("JPEG segment extends past end of data")
            }
            let (pStart, pEnd) = (pos + 2, pos + segLen)
            pos = pEnd

            try processSegment(
                marker: marker,
                bytes: bytes,
                pStart: pStart,
                pEnd: pEnd,
                limits: limits,
                scanCount: &scanCount,
                pos: &pos,
                ctx: &ctx
            )
        }
        guard ctx.hasSOF, scanCount > 0 else {
            throw .unsupportedMediaFormat("JPEG contains no decodable image scan")
        }
        let decoded = try reconstructRGBA(ctx: ctx)
        return JPEGCodec.applyExifOrientation(decoded, orientation: ctx.exifOrientation)
    }

    private static func nextMarker(
        in bytes: [UInt8],
        pos: inout Int,
        markerCount: inout Int
    ) throws(OfficeError) -> UInt8? {
        guard pos < bytes.count else { return nil }
        markerCount += 1
        if markerCount > 4_096 { throw .securityLimitExceeded("JPEG marker count exceeds limit") }
        while pos < bytes.count && bytes[pos] != 0xFF { pos += 1 }
        while pos < bytes.count && bytes[pos] == 0xFF { pos += 1 }
        guard pos < bytes.count else { return nil }
        let marker = bytes[pos]
        pos += 1
        return marker
    }

    private static func isStandaloneMarker(_ marker: UInt8) -> Bool {
        marker == 0x00 || marker == 0xD8 || marker == 0x01 || (marker >= 0xD0 && marker <= 0xD7)
    }

    private static func processSegment(
        marker: UInt8,
        bytes: [UInt8],
        pStart: Int,
        pEnd: Int,
        limits: SecurityLimits,
        scanCount: inout Int,
        pos: inout Int,
        ctx: inout FrameContext
    ) throws(OfficeError) {
        switch marker {
        case 0xE0:
            parseAPP0(bytes, start: pStart, end: pEnd, ctx: &ctx)
        case 0xE1:
            parseAPP1Exif(bytes, start: pStart, end: pEnd, ctx: &ctx)
        case 0xEE where pEnd - pStart >= 12:
            if bytes[pStart] == 0x41, bytes[pStart + 1] == 0x64, bytes[pStart + 2] == 0x6F,
               bytes[pStart + 3] == 0x62, bytes[pStart + 4] == 0x65 {
                ctx.adobeTransform = bytes[pStart + 11]
            }
        case 0xDB:
            try parseDQT(bytes, start: pStart, end: pEnd, into: &ctx.quantTables)
        case 0xC4:
            try parseDHT(bytes, start: pStart, end: pEnd, dc: &ctx.dcTables, ac: &ctx.acTables)
        case 0xDD:
            guard pEnd - pStart == 2 else { throw .unsupportedMediaFormat("Invalid JPEG DRI length") }
            ctx.restartInterval = (Int(bytes[pStart]) << 8) | Int(bytes[pStart + 1])
        case 0xC0, 0xC1, 0xC2:
            guard !ctx.hasSOF else { throw .unsupportedMediaFormat("Duplicate JPEG SOF marker") }
            ctx.isProgressive = marker == 0xC2
            ctx.hasSOF = true
            try parseSOF(bytes, start: pStart, end: pEnd, limits: limits, ctx: &ctx)
        case 0xDA:
            guard ctx.hasSOF else { throw .unsupportedMediaFormat("JPEG SOS before SOF") }
            scanCount += 1
            if scanCount > 64 { throw .securityLimitExceeded("JPEG scan count exceeds 64") }
            pos = try decodeSOS(bytes, pStart: pStart, pEnd: pEnd, ctx: &ctx)
        case 0xC3, 0xC5...0xCF:
            throw .unsupportedMediaFormat("Unsupported lossless or arithmetic JPEG SOF marker")
        default:
            break
        }
    }
}

// MARK: - JPEG Marker & Scan Decoding

extension JPEGDecoderEngine {
    private struct ExifReader {
        let bytes: [UInt8]
        let tiffBase: Int
        let tiffLen: Int
        let isLE: Bool

        init?(bytes: [UInt8], start: Int, end: Int) {
            guard end - start >= 14,
                  bytes[start] == 0x45, bytes[start + 1] == 0x78,
                  bytes[start + 2] == 0x69, bytes[start + 3] == 0x66,
                  bytes[start + 4] == 0x00, bytes[start + 5] == 0x00 else {
                return nil
            }
            let base = start + 6
            let len = end - base
            if bytes[base] == 0x49, bytes[base + 1] == 0x49, bytes[base + 2] == 0x2A, bytes[base + 3] == 0x00 {
                self.isLE = true
            } else if bytes[base] == 0x4D, bytes[base + 1] == 0x4D, bytes[base + 2] == 0x00, bytes[base + 3] == 0x2A {
                self.isLE = false
            } else {
                return nil
            }
            self.bytes = bytes
            self.tiffBase = base
            self.tiffLen = len
        }

        func u16(_ rel: Int) -> UInt16? {
            guard rel >= 0, rel + 2 <= tiffLen else { return nil }
            let p = tiffBase + rel
            return isLE
                ? (UInt16(bytes[p]) | (UInt16(bytes[p + 1]) << 8))
                : ((UInt16(bytes[p]) << 8) | UInt16(bytes[p + 1]))
        }

        func u32(_ rel: Int) -> UInt32? {
            guard rel >= 0, rel + 4 <= tiffLen else { return nil }
            let p = tiffBase + rel
            if isLE {
                return UInt32(bytes[p])
                    | (UInt32(bytes[p + 1]) << 8)
                    | (UInt32(bytes[p + 2]) << 16)
                    | (UInt32(bytes[p + 3]) << 24)
            }
            return (UInt32(bytes[p]) << 24)
                | (UInt32(bytes[p + 1]) << 16)
                | (UInt32(bytes[p + 2]) << 8)
                | UInt32(bytes[p + 3])
        }

        func readScalarInt(entryOffset eOff: Int, fieldType: UInt16) -> Int? {
            switch fieldType {
            case 1: return Int(bytes[tiffBase + eOff + 8])
            case 3: return u16(eOff + 8).map(Int.init)
            case 4: return u32(eOff + 8).flatMap { $0 <= 65_535 ? Int($0) : nil }
            default: return nil
            }
        }

        func readRational(entryOffset eOff: Int, fieldType: UInt16) -> Double? {
            guard fieldType == 5,
                  let rOff = u32(eOff + 8),
                  rOff <= UInt32(max(0, tiffLen - 8)),
                  let num = u32(Int(rOff)),
                  let den = u32(Int(rOff) + 4),
                  den > 0 else {
                return nil
            }
            let val = Double(num) / Double(den)
            return val > 0 ? val : nil
        }
    }

    fileprivate static func parseAPP0(_ bytes: [UInt8], start: Int, end: Int, ctx: inout FrameContext) {
        guard end - start >= 12, bytes[start] == 0x4A, bytes[start + 1] == 0x46,
              bytes[start + 2] == 0x49, bytes[start + 3] == 0x46, bytes[start + 4] == 0x00 else { return }
        let units = bytes[start + 7]
        let xDen = (Int(bytes[start + 8]) << 8) | Int(bytes[start + 9])
        let yDen = (Int(bytes[start + 10]) << 8) | Int(bytes[start + 11])
        guard xDen > 0, yDen > 0 else { return }
        if units == 1 {
            (ctx.dpiX, ctx.dpiY, ctx.hasJFIFDensity) = (Double(xDen), Double(yDen), true)
        } else if units == 2 {
            (ctx.dpiX, ctx.dpiY, ctx.hasJFIFDensity) = (Double(xDen) * 2.54, Double(yDen) * 2.54, true)
        }
    }

    fileprivate static func parseAPP1Exif(_ bytes: [UInt8], start: Int, end: Int, ctx: inout FrameContext) {
        guard let exif = ExifReader(bytes: bytes, start: start, end: end),
              let ifdOff32 = exif.u32(4),
              ifdOff32 >= 8,
              ifdOff32 <= UInt32(exif.tiffLen - 2),
              let rawCount = exif.u16(Int(ifdOff32)) else {
            return
        }
        let ifdOff = Int(ifdOff32)
        let count = min(Int(rawCount), 512)
        var (xRes, yRes, resUnit): (Double?, Double?, Int) = (nil, nil, 2)

        for idx in 0..<count {
            let eOff = ifdOff + 2 + idx * 12
            guard eOff + 12 <= exif.tiffLen,
                  let tag = exif.u16(eOff),
                  let fType = exif.u16(eOff + 2),
                  (exif.u32(eOff + 4) ?? 0) >= 1 else { break }
            applyExifTag(
                exif: exif, entryOffset: eOff, tag: tag, fieldType: fType,
                orientation: &ctx.exifOrientation, xRes: &xRes, yRes: &yRes, resUnit: &resUnit
            )
        }
        applyExifDensity(xRes: xRes, yRes: yRes, resUnit: resUnit, ctx: &ctx)
    }

    private static func applyExifTag(
        exif: ExifReader, entryOffset eOff: Int, tag: UInt16, fieldType fType: UInt16,
        orientation: inout Int, xRes: inout Double?, yRes: inout Double?, resUnit: inout Int
    ) {
        switch tag {
        case 0x0112:
            if let val = exif.readScalarInt(entryOffset: eOff, fieldType: fType), (1...8).contains(val) {
                orientation = val
            }
        case 0x011A: xRes = exif.readRational(entryOffset: eOff, fieldType: fType) ?? xRes
        case 0x011B: yRes = exif.readRational(entryOffset: eOff, fieldType: fType) ?? yRes
        case 0x0128: resUnit = exif.readScalarInt(entryOffset: eOff, fieldType: fType) ?? resUnit
        default: break
        }
    }

    private static func applyExifDensity(xRes: Double?, yRes: Double?, resUnit: Int, ctx: inout FrameContext) {
        guard !ctx.hasJFIFDensity, let rx = xRes, let ry = yRes, resUnit == 2 || resUnit == 3 else { return }
        let scale = resUnit == 3 ? 2.54 : 1.0
        (ctx.dpiX, ctx.dpiY) = (rx * scale, ry * scale)
    }

    fileprivate static func parseDQT(
        _ bytes: [UInt8],
        start: Int,
        end: Int,
        into quantTables: inout [[Int]?]
    ) throws(OfficeError) {
        var idx = start
        while idx < end {
            let info = bytes[idx]
            idx += 1
            let (precision, tableId) = (Int(info >> 4), Int(info & 0x0F))
            let entryBytes = precision == 0 ? 1 : 2
            guard tableId < 4, precision == 0 || precision == 1, idx + 64 * entryBytes <= end else {
                throw .unsupportedMediaFormat("Invalid or truncated JPEG DQT table")
            }
            var table = [Int](repeating: 1, count: 64)
            for zIdx in 0..<64 {
                let val = precision == 0 ? Int(bytes[idx]) : ((Int(bytes[idx]) << 8) | Int(bytes[idx + 1]))
                idx += entryBytes
                guard val > 0 else { throw .unsupportedMediaFormat("Zero factor in JPEG DQT") }
                table[JPEGCodec.zigzagOrder[zIdx]] = val
            }
            quantTables[tableId] = table
        }
    }

    fileprivate static func parseDHT(
        _ bytes: [UInt8],
        start: Int,
        end: Int,
        dc: inout [HuffmanDecoderTable?],
        ac: inout [HuffmanDecoderTable?]
    ) throws(OfficeError) {
        var idx = start
        while idx < end {
            guard idx + 17 <= end else { throw .unsupportedMediaFormat("Truncated JPEG DHT header") }
            let info = bytes[idx]
            idx += 1
            let (tableClass, tableId) = (Int(info >> 4), Int(info & 0x0F))
            guard tableClass == 0 || tableClass == 1, tableId < 4 else {
                throw .unsupportedMediaFormat("Invalid JPEG DHT table selector")
            }
            let counts = Array(bytes[idx..<(idx + 16)])
            idx += 16
            let totalSyms = counts.reduce(0) { $0 + Int($1) }
            guard totalSyms <= 256, idx + totalSyms <= end else {
                throw .unsupportedMediaFormat("Invalid JPEG DHT symbol count")
            }
            let table = try HuffmanDecoderTable(bits: counts, values: Array(bytes[idx..<(idx + totalSyms)]))
            idx += totalSyms
            if tableClass == 0 { dc[tableId] = table } else { ac[tableId] = table }
        }
    }

    fileprivate static func parseSOF(
        _ bytes: [UInt8],
        start: Int,
        end: Int,
        limits: SecurityLimits,
        ctx: inout FrameContext
    ) throws(OfficeError) {
        guard end - start >= 6, bytes[start] == 8 else {
            throw .unsupportedMediaFormat("Unsupported or truncated JPEG SOF header")
        }
        ctx.height = (Int(bytes[start + 1]) << 8) | Int(bytes[start + 2])
        ctx.width = (Int(bytes[start + 3]) << 8) | Int(bytes[start + 4])
        _ = try JPEGCodec.validateDimensions(width: ctx.width, height: ctx.height, limits: limits)

        let numComps = Int(bytes[start + 5])
        guard [1, 3, 4].contains(numComps), end - start == 6 + numComps * 3 else {
            throw .unsupportedMediaFormat("Unsupported JPEG component count: \(numComps)")
        }
        var seen = Set<UInt8>()
        var mcuUnits = 0
        (ctx.maxH, ctx.maxV) = (1, 1)
        var parsed = [ComponentSpec]()

        for cIdx in 0..<numComps {
            let base = start + 6 + cIdx * 3
            let (cId, hSamp, vSamp, qId) = (
                bytes[base], Int(bytes[base + 1] >> 4), Int(bytes[base + 1] & 0x0F), Int(bytes[base + 2])
            )
            guard !seen.contains(cId), (1...4).contains(hSamp), (1...4).contains(vSamp), qId < 4 else {
                throw .unsupportedMediaFormat("Invalid JPEG component sampling factor")
            }
            seen.insert(cId)
            ctx.maxH = max(ctx.maxH, hSamp)
            ctx.maxV = max(ctx.maxV, vSamp)
            mcuUnits += hSamp * vSamp
            parsed.append(ComponentSpec(id: cId, hSamp: hSamp, vSamp: vSamp, quantId: qId))
        }
        guard mcuUnits <= 10 else { throw .unsupportedMediaFormat("JPEG MCU data units exceed ITU-T.81 limit") }

        ctx.mcuCols = (ctx.width + ctx.maxH * 8 - 1) / (ctx.maxH * 8)
        ctx.mcuRows = (ctx.height + ctx.maxV * 8 - 1) / (ctx.maxV * 8)
        var totalCoeffBytes = 0
        for idx in 0..<parsed.count {
            let (bx, by) = (ctx.mcuCols * parsed[idx].hSamp, ctx.mcuRows * parsed[idx].vSamp)
            (parsed[idx].strideBlocksX, parsed[idx].strideBlocksY) = (bx, by)
            parsed[idx].sampledWidth = (ctx.width * parsed[idx].hSamp + ctx.maxH - 1) / ctx.maxH
            parsed[idx].sampledHeight = (ctx.height * parsed[idx].vSamp + ctx.maxV - 1) / ctx.maxV
            let (blocks, o1) = bx.multipliedReportingOverflow(by: by)
            let (coeffsCount, o2) = blocks.multipliedReportingOverflow(by: 64)
            let (cBytes, o3) = coeffsCount.multipliedReportingOverflow(by: 2)
            let (acc, o4) = totalCoeffBytes.addingReportingOverflow(cBytes)
            guard !o1, !o2, !o3, !o4, acc <= max(limits.maxEntryUncompressedSize * 2, 67_108_864) else {
                throw .securityLimitExceeded("JPEG coefficient buffer exceeds memory limit")
            }
            totalCoeffBytes = acc
            parsed[idx].coeffs = [Int16](repeating: 0, count: coeffsCount)
        }
        ctx.components = parsed
    }

    fileprivate static func decodeSOS(
        _ bytes: [UInt8],
        pStart: Int,
        pEnd: Int,
        ctx: inout FrameContext
    ) throws(OfficeError) -> Int {
        guard pEnd - pStart >= 4 else { throw .unsupportedMediaFormat("Truncated JPEG SOS header") }
        let ns = Int(bytes[pStart])
        guard ns >= 1, ns <= ctx.components.count, pEnd - pStart == 4 + ns * 2 else {
            throw .unsupportedMediaFormat("Invalid JPEG SOS component selector count")
        }
        var (compIndices, dcIds, acIds) = ([Int](), [Int](), [Int]())
        for idx in 0..<ns {
            let cs = bytes[pStart + 1 + idx * 2]
            let (td, ta) = (Int(bytes[pStart + 2 + idx * 2] >> 4), Int(bytes[pStart + 2 + idx * 2] & 0x0F))
            guard td < 4, ta < 4, let cIdx = ctx.components.firstIndex(where: { $0.id == cs }) else {
                throw .unsupportedMediaFormat("Unmatched JPEG SOS component selector")
            }
            compIndices.append(cIdx)
            dcIds.append(td)
            acIds.append(ta)
        }

        let spec = pStart + 1 + ns * 2
        let band = ScanBand(
            isProgressive: ctx.isProgressive, ss: Int(bytes[spec]), se: Int(bytes[spec + 1]),
            ah: Int(bytes[spec + 2] >> 4), al: Int(bytes[spec + 2] & 0x0F)
        )
        try validateBand(band, ns: ns)

        var reader = EntropyReader(bytes: bytes, pos: pEnd)
        var dcPred = [Int](repeating: 0, count: ctx.components.count)
        var (eobRun, restartsLeft) = (0, ctx.restartInterval)

        if ns == 1 {
            let cIdx = compIndices[0]
            let blocksX = (ctx.components[cIdx].sampledWidth + 7) / 8
            let blocksY = (ctx.components[cIdx].sampledHeight + 7) / 8
            let strideX = ctx.components[cIdx].strideBlocksX
            for by in 0..<blocksY {
                for bx in 0..<blocksX {
                    handleRestartIfNeeded(ctx.restartInterval, &restartsLeft, &reader, &dcPred, &eobRun)
                    try decodeBlock(
                        coeffs: &ctx.components[cIdx].coeffs, offset: (by * strideX + bx) * 64,
                        band: band, dcTable: ctx.dcTables[dcIds[0]], acTable: ctx.acTables[acIds[0]],
                        dcPred: &dcPred[cIdx], eobRun: &eobRun, reader: &reader
                    )
                    if ctx.restartInterval > 0 { restartsLeft -= 1 }
                }
            }
        } else {
            for my in 0..<ctx.mcuRows {
                for mx in 0..<ctx.mcuCols {
                    handleRestartIfNeeded(ctx.restartInterval, &restartsLeft, &reader, &dcPred, &eobRun)
                    for sIdx in 0..<ns {
                        let cIdx = compIndices[sIdx]
                        let (hSamp, vSamp, strideX) = (
                            ctx.components[cIdx].hSamp, ctx.components[cIdx].vSamp, ctx.components[cIdx].strideBlocksX
                        )
                        for vy in 0..<vSamp {
                            for hx in 0..<hSamp {
                                let off = ((my * vSamp + vy) * strideX + (mx * hSamp + hx)) * 64
                                try decodeBlock(
                                    coeffs: &ctx.components[cIdx].coeffs, offset: off, band: band,
                                    dcTable: ctx.dcTables[dcIds[sIdx]], acTable: ctx.acTables[acIds[sIdx]],
                                    dcPred: &dcPred[cIdx], eobRun: &eobRun, reader: &reader
                                )
                            }
                        }
                    }
                    if ctx.restartInterval > 0 { restartsLeft -= 1 }
                }
            }
        }
        return reader.pos
    }

    private static func validateBand(_ band: ScanBand, ns: Int) throws(OfficeError) {
        guard band.ss <= band.se, band.se < 64, band.ah <= 13, band.al <= 13 else {
            throw .unsupportedMediaFormat("Invalid JPEG SOS spectral selection")
        }
        if !band.isProgressive {
            guard band.ss == 0, band.se == 63, band.ah == 0, band.al == 0 else {
                throw .unsupportedMediaFormat("Invalid spectral parameters in baseline JPEG")
            }
        } else if band.ss > 0 {
            guard ns == 1 else { throw .unsupportedMediaFormat("Progressive AC scan requires 1 component") }
        } else if band.se != 0 {
            throw .unsupportedMediaFormat("Progressive DC scan cannot include AC")
        }
    }

    @inline(__always)
    private static func handleRestartIfNeeded(
        _ interval: Int,
        _ remaining: inout Int,
        _ reader: inout EntropyReader,
        _ dcPred: inout [Int],
        _ eobRun: inout Int
    ) {
        guard interval > 0, remaining == 0 else { return }
        reader.resetForRestart()
        for idx in 0..<dcPred.count { dcPred[idx] = 0 }
        eobRun = 0
        remaining = interval
    }

    private static func decodeBlock(
        coeffs: inout [Int16],
        offset: Int,
        band: ScanBand,
        dcTable: HuffmanDecoderTable?,
        acTable: HuffmanDecoderTable?,
        dcPred: inout Int,
        eobRun: inout Int,
        reader: inout EntropyReader
    ) throws(OfficeError) {
        if !band.isProgressive {
            try decodeBaselineBlock(
                coeffs: &coeffs, offset: offset, dcTable: dcTable, acTable: acTable, dcPred: &dcPred, reader: &reader
            )
        } else if band.ss == 0 {
            if band.ah == 0 {
                guard let dcHuff = dcTable else { throw .unsupportedMediaFormat("Missing progressive DC table") }
                let dcSym = Int(try reader.decodeSymbol(dcHuff))
                guard dcSym <= 15 else { throw .unsupportedMediaFormat("Invalid progressive DC category") }
                dcPred += reader.receiveSigned(dcSym)
                coeffs[offset] = Int16(clamping: dcPred << band.al)
            } else if reader.readBits(1) != 0 {
                coeffs[offset] |= Int16(1 << band.al)
            }
        } else if band.ah == 0 {
            try decodeProgressiveACFirst(
                coeffs: &coeffs, offset: offset, band: band, acTable: acTable, eobRun: &eobRun, reader: &reader
            )
        } else {
            try decodeACRefineBlock(
                coeffs: &coeffs, offset: offset, ss: band.ss, se: band.se, al: band.al,
                acTable: acTable, eobRun: &eobRun, reader: &reader
            )
        }
    }

    private static func decodeBaselineBlock(
        coeffs: inout [Int16],
        offset: Int,
        dcTable: HuffmanDecoderTable?,
        acTable: HuffmanDecoderTable?,
        dcPred: inout Int,
        reader: inout EntropyReader
    ) throws(OfficeError) {
        guard let dcHuff = dcTable, let acHuff = acTable else {
            throw .unsupportedMediaFormat("Missing JPEG baseline Huffman table")
        }
        let dcSym = Int(try reader.decodeSymbol(dcHuff))
        guard dcSym <= 15 else { throw .unsupportedMediaFormat("Invalid JPEG DC category") }
        dcPred += reader.receiveSigned(dcSym)
        coeffs[offset] = Int16(clamping: dcPred)
        var kIdx = 1
        while kIdx < 64 {
            let rs = Int(try reader.decodeSymbol(acHuff))
            let (run, cat) = (rs >> 4, rs & 0x0F)
            if cat == 0 {
                if run == 15 { kIdx += 16 } else { break }
            } else {
                kIdx += run
                guard kIdx < 64 else { throw .unsupportedMediaFormat("JPEG AC run overflow") }
                coeffs[offset + JPEGCodec.zigzagOrder[kIdx]] = Int16(clamping: reader.receiveSigned(cat))
                kIdx += 1
            }
        }
    }

    private static func decodeProgressiveACFirst(
        coeffs: inout [Int16],
        offset: Int,
        band: ScanBand,
        acTable: HuffmanDecoderTable?,
        eobRun: inout Int,
        reader: inout EntropyReader
    ) throws(OfficeError) {
        if eobRun > 0 {
            eobRun -= 1
            return
        }
        guard let acHuff = acTable else { throw .unsupportedMediaFormat("Missing progressive AC table") }
        var kIdx = band.ss
        while kIdx <= band.se {
            let rs = Int(try reader.decodeSymbol(acHuff))
            let (run, cat) = (rs >> 4, rs & 0x0F)
            if cat == 0 {
                if run == 15 {
                    kIdx += 16
                } else {
                    eobRun = (1 << run) - 1 + (run > 0 ? reader.readBits(run) : 0)
                    break
                }
            } else {
                kIdx += run
                guard kIdx <= band.se else { throw .unsupportedMediaFormat("Progressive AC run overflow") }
                coeffs[offset + JPEGCodec.zigzagOrder[kIdx]] = Int16(clamping: reader.receiveSigned(cat) << band.al)
                kIdx += 1
            }
        }
    }

    private static func decodeACRefineBlock(
        coeffs: inout [Int16],
        offset: Int,
        ss: Int,
        se: Int,
        al: Int,
        acTable: HuffmanDecoderTable?,
        eobRun: inout Int,
        reader: inout EntropyReader
    ) throws(OfficeError) {
        let (posBit, negBit) = (Int16(1 << al), Int16(-(1 << al)))
        var kIdx = ss
        if eobRun == 0 {
            guard let acHuff = acTable else {
                throw .unsupportedMediaFormat("Missing progressive AC refinement table")
            }
            while kIdx <= se {
                let rs = Int(try reader.decodeSymbol(acHuff))
                var zeros = rs >> 4
                let cat = rs & 0x0F
                var newVal: Int16 = 0
                if cat == 0 {
                    if zeros < 15 {
                        eobRun = (1 << zeros) + (zeros > 0 ? reader.readBits(zeros) : 0)
                        break
                    }
                } else if cat == 1 {
                    newVal = reader.readBits(1) != 0 ? posBit : negBit
                } else {
                    throw .unsupportedMediaFormat("Invalid progressive AC refinement category")
                }
                while kIdx <= se {
                    let pos = offset + JPEGCodec.zigzagOrder[kIdx]
                    let cur = coeffs[pos]
                    if cur != 0 {
                        if reader.readBits(1) != 0 { coeffs[pos] = cur > 0 ? (cur &+ posBit) : (cur &+ negBit) }
                    } else if zeros == 0 {
                        break
                    } else {
                        zeros -= 1
                    }
                    kIdx += 1
                }
                if newVal != 0 && kIdx <= se { coeffs[offset + JPEGCodec.zigzagOrder[kIdx]] = newVal }
                kIdx += 1
            }
        }
        if eobRun > 0 {
            while kIdx <= se {
                let pos = offset + JPEGCodec.zigzagOrder[kIdx]
                let cur = coeffs[pos]
                if cur != 0 && reader.readBits(1) != 0 { coeffs[pos] = cur > 0 ? (cur &+ posBit) : (cur &+ negBit) }
                kIdx += 1
            }
            eobRun -= 1
        }
    }

    fileprivate static func reconstructRGBA(ctx: FrameContext) throws(OfficeError) -> JPEGCodec.DecodedRGBAImage {
        var (planes, planeW) = ([[UInt8]](), [Int]())
        var scratch = [Double](repeating: 0, count: 64)
        var blockOut = [UInt8](repeating: 0, count: 64)

        for comp in ctx.components {
            guard let qTable = ctx.quantTables[comp.quantId] else {
                throw .unsupportedMediaFormat("Missing JPEG quantization table \(comp.quantId)")
            }
            let (pw, ph) = (comp.strideBlocksX * 8, comp.strideBlocksY * 8)
            var plane = [UInt8](repeating: 0, count: pw * ph)
            comp.coeffs.withUnsafeBufferPointer { buf in
                for by in 0..<comp.strideBlocksY {
                    for bx in 0..<comp.strideBlocksX {
                        let base = (by * comp.strideBlocksX + bx) * 64
                        let slice = UnsafeBufferPointer(start: buf.baseAddress.map { $0 + base }, count: 64)
                        JPEGCodec.inverseDCT8x8(coeffs: slice, quant: qTable, scratch: &scratch, output: &blockOut)
                        for dy in 0..<8 {
                            let (dstRow, srcRow) = ((by * 8 + dy) * pw + bx * 8, dy * 8)
                            for dx in 0..<8 { plane[dstRow + dx] = blockOut[srcRow + dx] }
                        }
                    }
                }
            }
            planes.append(plane)
            planeW.append(pw)
        }

        var rgba = [UInt8](repeating: 255, count: ctx.width * ctx.height * 4)
        if ctx.components.count == 1 {
            let (pw, yPlane) = (planeW[0], planes[0])
            for py in 0..<ctx.height {
                for px in 0..<ctx.width {
                    let lum = yPlane[py * pw + px]
                    let dst = (py * ctx.width + px) * 4
                    (rgba[dst], rgba[dst + 1], rgba[dst + 2], rgba[dst + 3]) = (lum, lum, lum, 255)
                }
            }
        } else {
            convertMultiComponentPlanes(ctx: ctx, planes: planes, planeW: planeW, into: &rgba)
        }
        return JPEGCodec.DecodedRGBAImage(
            width: ctx.width,
            height: ctx.height,
            rgba: rgba,
            dpiX: ctx.dpiX,
            dpiY: ctx.dpiY
        )
    }

    private static func convertMultiComponentPlanes(
        ctx: FrameContext,
        planes: [[UInt8]],
        planeW: [Int],
        into rgba: inout [UInt8]
    ) {
        let isDirectRGB = ctx.components.count == 3 && (
            ctx.adobeTransform == 0
            || (ctx.components[0].id == 0x52 && ctx.components[1].id == 0x47 && ctx.components[2].id == 0x42)
        )
        for py in 0..<ctx.height {
            for px in 0..<ctx.width {
                let c0 = samplePlane(planes[0], planeW[0], ctx.components[0], ctx.maxH, ctx.maxV, px, py)
                let c1 = samplePlane(planes[1], planeW[1], ctx.components[1], ctx.maxH, ctx.maxV, px, py)
                let c2 = samplePlane(planes[2], planeW[2], ctx.components[2], ctx.maxH, ctx.maxV, px, py)
                let dst = (py * ctx.width + px) * 4
                if isDirectRGB {
                    (rgba[dst], rgba[dst + 1], rgba[dst + 2]) = (
                        JPEGCodec.clampByte(c0), JPEGCodec.clampByte(c1), JPEGCodec.clampByte(c2)
                    )
                } else if ctx.components.count == 4 {
                    let kVal = samplePlane(planes[3], planeW[3], ctx.components[3], ctx.maxH, ctx.maxV, px, py) / 255.0
                    if ctx.adobeTransform == 2 {
                        let (cb, cr) = (c1 - 128.0, c2 - 128.0)
                        let rInv = 255.0 - min(255.0, max(0.0, c0 + 1.402 * cr))
                        let gInv = 255.0 - min(255.0, max(0.0, c0 - 0.344136 * cb - 0.714136 * cr))
                        let bInv = 255.0 - min(255.0, max(0.0, c0 + 1.772 * cb))
                        (rgba[dst], rgba[dst + 1], rgba[dst + 2]) = (
                            JPEGCodec.clampByte(rInv * kVal),
                            JPEGCodec.clampByte(gInv * kVal),
                            JPEGCodec.clampByte(bInv * kVal)
                        )
                    } else {
                        (rgba[dst], rgba[dst + 1], rgba[dst + 2]) = (
                            JPEGCodec.clampByte(c0 * kVal),
                            JPEGCodec.clampByte(c1 * kVal),
                            JPEGCodec.clampByte(c2 * kVal)
                        )
                    }
                } else {
                    let (cb, cr) = (c1 - 128.0, c2 - 128.0)
                    rgba[dst] = JPEGCodec.clampByte(c0 + 1.402 * cr)
                    rgba[dst + 1] = JPEGCodec.clampByte(c0 - 0.344136 * cb - 0.714136 * cr)
                    rgba[dst + 2] = JPEGCodec.clampByte(c0 + 1.772 * cb)
                }
            }
        }
    }

    @inline(__always)
    private static func samplePlane(
        _ plane: [UInt8],
        _ strideW: Int,
        _ comp: ComponentSpec,
        _ maxH: Int,
        _ maxV: Int,
        _ px: Int,
        _ py: Int
    ) -> Double {
        if comp.hSamp == maxH && comp.vSamp == maxV { return Double(plane[py * strideW + px]) }
        let fx = ((Double(px) + 0.5) * Double(comp.hSamp) / Double(maxH)) - 0.5
        let fy = ((Double(py) + 0.5) * Double(comp.vSamp) / Double(maxV)) - 0.5
        let floorX = fx.rounded(.down)
        let floorY = fy.rounded(.down)
        let (x0, y0) = (max(0, min(comp.sampledWidth - 1, Int(floorX))), max(0, min(comp.sampledHeight - 1, Int(floorY))))
        let (x1, y1) = (max(0, min(comp.sampledWidth - 1, x0 + 1)), max(0, min(comp.sampledHeight - 1, y0 + 1)))
        let (tx, ty) = (max(0.0, min(1.0, fx - floorX)), max(0.0, min(1.0, fy - floorY)))
        let top = Double(plane[y0 * strideW + x0]) * (1.0 - tx) + Double(plane[y0 * strideW + x1]) * tx
        let bot = Double(plane[y1 * strideW + x0]) * (1.0 - tx) + Double(plane[y1 * strideW + x1]) * tx
        return top + (bot - top) * ty
    }
}
