import Foundation
import SwiftOfficeCore

/// Compact Font Format (`'CFF '`, v1.0) parser and Adobe Type 2 CharString interpreter
/// operating directly over zero-copy `Data` slices.
package struct CFFTable: Sendable {
    struct ByteRange: Sendable {
        let start: Int
        let length: Int

        var end: Int { start + length }
    }

    struct FontDictInfo: Sendable {
        var localSubrs: [ByteRange] = []
        var localBias: Int = 107
        var privateRange: ByteRange?
        var localSubrsRawRange: ByteRange?
        var fontMatrix: [Double]?
    }

    struct RawSliceReader {
        let data: Data
        let base: Int
        let count: Int

        @inline(__always)
        subscript(_ off: Int) -> UInt8 {
            data[base + off]
        }

        func bytes(in range: ByteRange) -> [UInt8] {
            guard range.length > 0, range.start >= 0, range.end <= count else { return [] }
            return [UInt8](data[(base + range.start)..<(base + range.end)])
        }
    }

    let containerData: Data
    let baseIndex: Int
    let tableLength: Int

    package let isCIDKeyed: Bool
    package let cidRegistry: String
    package let cidOrdering: String
    package let cidSupplement: Int
    package let numGlyphs: Int
    let topFontMatrix: [Double]?
    let charStrings: [ByteRange]
    let charStringsRawRange: ByteRange
    let globalSubrs: [ByteRange]
    let globalSubrsRawRange: ByteRange
    let globalBias: Int
    let defaultFD: FontDictInfo
    let fdInfos: [FontDictInfo]
    let fdSelectOffset: Int
    let charsetOffset: Int

    package init?(cffData: Data) {
        self.init(containerData: cffData, tableOffset: 0, tableLength: cffData.count)
    }

    package init?(containerData: Data, tableOffset: Int, tableLength: Int) {
        guard tableOffset >= 0, tableLength >= 16, tableOffset + tableLength <= containerData.count else {
            return nil
        }
        let base = containerData.startIndex + tableOffset
        let raw = RawSliceReader(data: containerData, base: base, count: tableLength)
        guard raw[0] == 1 else { return nil }
        let hdrSize = Int(raw[2])
        guard hdrSize >= 4, hdrSize <= raw.count else { return nil }

        var cursor = hdrSize
        guard let nameIdx = Self.parseIndex(in: raw, at: cursor) else { return nil }
        cursor = nameIdx.nextOffset
        guard let topDictIdx = Self.parseIndex(in: raw, at: cursor),
              let topDictRange = topDictIdx.items.first else { return nil }
        cursor = topDictIdx.nextOffset
        guard let stringIdx = Self.parseIndex(in: raw, at: cursor) else { return nil }
        cursor = stringIdx.nextOffset
        let gsubrStart = cursor
        guard let gsubrIdx = Self.parseIndex(in: raw, at: gsubrStart) else { return nil }

        let topDict = Self.parseDict(in: raw, range: topDictRange)
        guard let csOff = topDict.charStringsOffset,
              csOff >= 0, csOff < raw.count,
              let csIdx = Self.parseIndex(in: raw, at: csOff),
              !csIdx.items.isEmpty else {
            return nil
        }

        self.containerData = containerData
        self.baseIndex = base
        self.tableLength = tableLength
        self.isCIDKeyed = topDict.hasROS
        if let ros = topDict.rosOperands {
            self.cidRegistry = Self.resolveSID(ros.regSID, stringItems: stringIdx.items, in: raw) ?? "Adobe"
            self.cidOrdering = Self.resolveSID(ros.ordSID, stringItems: stringIdx.items, in: raw) ?? "Identity"
            self.cidSupplement = ros.sup
        } else {
            self.cidRegistry = "Adobe"
            self.cidOrdering = "Identity"
            self.cidSupplement = 0
        }
        self.topFontMatrix = topDict.fontMatrix
        self.charStrings = csIdx.items
        self.charStringsRawRange = ByteRange(start: csOff, length: csIdx.nextOffset - csOff)
        self.numGlyphs = csIdx.items.count
        self.globalSubrs = gsubrIdx.items
        self.globalSubrsRawRange = ByteRange(start: gsubrStart, length: gsubrIdx.nextOffset - gsubrStart)
        self.globalBias = Self.subroutineBias(count: gsubrIdx.items.count)
        self.charsetOffset = topDict.charsetOffset ?? 0
        self.fdSelectOffset = topDict.fdSelectOffset ?? 0

        self.defaultFD = Self.parseLocalSubrs(
            in: raw,
            privateSize: topDict.privateSize,
            privateOffset: topDict.privateOffset,
            fontMatrix: topDict.fontMatrix
        )

        if let fdArrOff = topDict.fdArrayOffset,
           fdArrOff > 0, fdArrOff < raw.count,
           let fdIdx = Self.parseIndex(in: raw, at: fdArrOff) {
            self.fdInfos = fdIdx.items.map { itemRange in
                let fdDict = Self.parseDict(in: raw, range: itemRange)
                return Self.parseLocalSubrs(
                    in: raw,
                    privateSize: fdDict.privateSize,
                    privateOffset: fdDict.privateOffset,
                    fontMatrix: fdDict.fontMatrix
                )
            }
        } else {
            self.fdInfos = []
        }
    }

    var reader: RawSliceReader {
        RawSliceReader(data: containerData, base: baseIndex, count: tableLength)
    }

    /// Maps `glyphID` to the 16-bit PDF character code expected by `/CIDFontType0` + `/Identity-H`.
    package func pdfCharacterCode(forGlyphID glyphID: UInt16) -> UInt16 {
        let gid = Int(glyphID)
        guard gid > 0, gid < numGlyphs, isCIDKeyed, charsetOffset > 2, charsetOffset < tableLength else {
            return glyphID
        }
        return lookupCharsetCID(forGID: gid, in: reader) ?? glyphID
    }

    /// Evaluates the Type 2 CharString for `glyphID` into font-design-space `CanvasPathSegment`s (Y-up).
    package func outlineSegments(forGlyphID glyphID: UInt16) -> [CanvasPathSegment]? {
        outlineSegments(forGlyphID: glyphID, allowSEAC: true)
    }

    private func outlineSegments(forGlyphID glyphID: UInt16, allowSEAC: Bool) -> [CanvasPathSegment]? {
        let gid = Int(glyphID)
        guard gid >= 0, gid < charStrings.count else { return nil }
        let csRange = charStrings[gid]
        let raw = reader
        let (localSubrs, localBias) = resolveLocalSubrs(forGID: gid, in: raw)

        var vm = Type2Interpreter(
            data: containerData,
            baseIndex: baseIndex,
            tableLength: tableLength,
            globalSubrs: globalSubrs,
            globalBias: globalBias,
            localSubrs: localSubrs,
            localBias: localBias
        )
        vm.execute(range: csRange, depth: 0)
        vm.finishOpenContour()
        var result = vm.segments
        if allowSEAC, !isCIDKeyed, let seac = vm.seacComponents {
            if let baseGID = glyphIDForStandardEncoding(seac.bchar),
               let baseSegs = outlineSegments(forGlyphID: baseGID, allowSEAC: false) {
                result.append(contentsOf: baseSegs)
            }
            if let accGID = glyphIDForStandardEncoding(seac.achar),
               let accSegs = outlineSegments(forGlyphID: accGID, allowSEAC: false) {
                for seg in accSegs {
                    result.append(Self.translateSegment(seg, dx: seac.adx, dy: seac.ady))
                }
            }
        }
        return result
    }
}

// MARK: - CFF INDEX, DICT, FDSelect and Charset Parsing

extension CFFTable {
    private struct ParsedIndex {
        let items: [ByteRange]
        let nextOffset: Int
    }

    private struct ParsedDict {
        var charsetOffset: Int?
        var charStringsOffset: Int?
        var privateSize: Int?
        var privateOffset: Int?
        var subrsRelativeOffset: Int?
        var fdArrayOffset: Int?
        var fdSelectOffset: Int?
        var fontMatrix: [Double]?
        var rosOperands: (regSID: Int, ordSID: Int, sup: Int)?
        var hasROS = false
    }

    private static func subroutineBias(count: Int) -> Int {
        if count < 1_240 { return 107 }
        if count < 33_900 { return 1_131 }
        return 32_768
    }

    private static func parseIndex(in raw: RawSliceReader, at offset: Int) -> ParsedIndex? {
        guard offset >= 0, offset + 2 <= raw.count else { return nil }
        let count = (Int(raw[offset]) << 8) | Int(raw[offset + 1])
        if count == 0 {
            return ParsedIndex(items: [], nextOffset: offset + 2)
        }
        guard offset + 3 <= raw.count else { return nil }
        let offSize = Int(raw[offset + 2])
        guard (1...4).contains(offSize) else { return nil }
        let offTableStart = offset + 3
        let (offTableBytes, ov) = (count + 1).multipliedReportingOverflow(by: offSize)
        guard !ov, offTableStart + offTableBytes <= raw.count else { return nil }

        let dataBase = offTableStart + offTableBytes - 1
        var prev = readOffset(in: raw, at: offTableStart, size: offSize)
        guard prev >= 1 else { return nil }

        var items = [ByteRange]()
        items.reserveCapacity(count)
        for idx in 1...count {
            let next = readOffset(in: raw, at: offTableStart + idx * offSize, size: offSize)
            guard next >= prev, next <= raw.count - dataBase else { return nil }
            items.append(ByteRange(start: dataBase + prev, length: next - prev))
            prev = next
        }
        return ParsedIndex(items: items, nextOffset: dataBase + prev)
    }

    private static func readOffset(in raw: RawSliceReader, at pos: Int, size: Int) -> Int {
        var val = 0
        for idx in 0..<size {
            val = (val << 8) | Int(raw[pos + idx])
        }
        return val
    }

    private static func parseLocalSubrs(
        in raw: RawSliceReader,
        privateSize: Int?,
        privateOffset: Int?,
        fontMatrix: [Double]?
    ) -> FontDictInfo {
        guard let pSize = privateSize, let pOff = privateOffset,
              pSize > 0, pOff >= 0, pOff + pSize <= raw.count else {
            return FontDictInfo(fontMatrix: fontMatrix)
        }
        let pRange = ByteRange(start: pOff, length: pSize)
        let privDict = parseDict(in: raw, range: pRange)
        guard let subrsRel = privDict.subrsRelativeOffset else {
            return FontDictInfo(privateRange: pRange, fontMatrix: fontMatrix)
        }
        let subrsAbs = pOff + subrsRel
        guard subrsAbs >= 0, subrsAbs < raw.count,
              let subrsIdx = parseIndex(in: raw, at: subrsAbs) else {
            return FontDictInfo(privateRange: pRange, fontMatrix: fontMatrix)
        }
        return FontDictInfo(
            localSubrs: subrsIdx.items,
            localBias: subroutineBias(count: subrsIdx.items.count),
            privateRange: pRange,
            localSubrsRawRange: ByteRange(start: subrsAbs, length: subrsIdx.nextOffset - subrsAbs),
            fontMatrix: fontMatrix
        )
    }

    private static func parseDict(in raw: RawSliceReader, range: ByteRange) -> ParsedDict {
        var out = ParsedDict()
        var operands = [Double]()
        var pos = range.start
        let end = min(raw.count, range.end)

        while pos < end {
            let b0 = raw[pos]
            pos += 1
            if b0 <= 21 {
                var opCode = Int(b0)
                if b0 == 12 {
                    guard pos < end else { break }
                    opCode = 1_200 + Int(raw[pos])
                    pos += 1
                }
                applyDictOperator(opCode, operands: operands, into: &out)
                operands.removeAll(keepingCapacity: true)
            } else if let num = decodeDictNumber(firstByte: b0, in: raw, pos: &pos, end: end) {
                if operands.count < 64 { operands.append(num) }
            } else {
                break
            }
        }
        return out
    }

    /// Font programs are untrusted: reals and arithmetic can leave the range of `Int`, or not be numbers at all.
    static func integer(_ value: Double) -> Int {
        // Beyond the end of any font, and the sum of two still fits a 32-bit `Int`.
        clampedInt(value, min: Int(Int32.min / 2), max: Int(Int32.max / 2))
    }

    private static func finiteReal(_ text: String) -> Double {
        guard let value = Double(text), value.isFinite else { return 0 }
        return value
    }

    private static func applyDictOperator(_ op: Int, operands: [Double], into out: inout ParsedDict) {
        switch op {
        case 15:
            if let v = operands.last { out.charsetOffset = integer(v) }
        case 17:
            if let v = operands.last { out.charStringsOffset = integer(v) }
        case 18:
            if operands.count >= 2 {
                out.privateSize = integer(operands[operands.count - 2])
                out.privateOffset = integer(operands[operands.count - 1])
            }
        case 19:
            if let v = operands.last { out.subrsRelativeOffset = integer(v) }
        case 1_207:
            if operands.count >= 6 {
                out.fontMatrix = Array(operands.suffix(6))
            }
        case 1_230:
            out.hasROS = true
            if operands.count >= 3 {
                let n = operands.count
                out.rosOperands = (
                    regSID: integer(operands[n - 3]),
                    ordSID: integer(operands[n - 2]),
                    sup: max(0, integer(operands[n - 1]))
                )
            }
        case 1_236:
            if let v = operands.last { out.fdArrayOffset = integer(v) }
        case 1_237:
            if let v = operands.last { out.fdSelectOffset = integer(v) }
        default:
            break
        }
    }

    private static func resolveSID(_ sid: Int, stringItems: [ByteRange], in raw: RawSliceReader) -> String? {
        if sid == 140 { return "Adobe" }
        if sid == 141 { return "Identity" }
        let customIdx = sid - 391
        guard customIdx >= 0, customIdx < stringItems.count else { return nil }
        let bytes = raw.bytes(in: stringItems[customIdx]).filter { $0 >= 0x20 && $0 < 0x7F }
        return bytes.isEmpty ? nil : String(decoding: bytes, as: UTF8.self)
    }

    static func decodeDictNumber(
        firstByte b0: UInt8,
        in raw: RawSliceReader,
        pos: inout Int,
        end: Int
    ) -> Double? {
        if b0 == 28 {
            guard pos + 2 <= end else { return nil }
            let val = Int16(bitPattern: (UInt16(raw[pos]) << 8) | UInt16(raw[pos + 1]))
            pos += 2
            return Double(val)
        }
        if b0 == 29 {
            guard pos + 4 <= end else { return nil }
            let u32 = (UInt32(raw[pos]) << 24) | (UInt32(raw[pos + 1]) << 16)
                | (UInt32(raw[pos + 2]) << 8) | UInt32(raw[pos + 3])
            pos += 4
            return Double(Int32(bitPattern: u32))
        }
        if b0 == 30 {
            return decodeDictBCDReal(in: raw, pos: &pos, end: end)
        }
        if (32...246).contains(b0) {
            return Double(Int(b0) - 139)
        }
        if (247...250).contains(b0) {
            guard pos < end else { return nil }
            let b1 = Int(raw[pos]); pos += 1
            return Double((Int(b0) - 247) * 256 + b1 + 108)
        }
        if (251...254).contains(b0) {
            guard pos < end else { return nil }
            let b1 = Int(raw[pos]); pos += 1
            return Double(-(Int(b0) - 251) * 256 - b1 - 108)
        }
        return nil
    }

    private static func decodeDictBCDReal(in raw: RawSliceReader, pos: inout Int, end: Int) -> Double? {
        var str = ""
        while pos < end && str.count < 64 {
            let byte = raw[pos]
            pos += 1
            for nibble in [byte >> 4, byte & 0x0F] {
                switch nibble {
                case 0...9: str.append(Character(UnicodeScalar(48 + Int(nibble))!))
                case 0x0A: str.append(".")
                case 0x0B: str.append("e")
                case 0x0C: str.append("e-")
                case 0x0E: str.append("-")
                case 0x0F: return finiteReal(str)
                default: break
                }
            }
        }
        return finiteReal(str)
    }

    private func resolveLocalSubrs(forGID gid: Int, in raw: RawSliceReader) -> ([ByteRange], Int) {
        guard !fdInfos.isEmpty, fdSelectOffset > 0, fdSelectOffset < raw.count else {
            return (defaultFD.localSubrs, defaultFD.localBias)
        }
        let fdIdx = lookupFDIndex(forGID: gid, in: raw)
        guard let fdIdx, fdIdx >= 0, fdIdx < fdInfos.count else {
            return (defaultFD.localSubrs, defaultFD.localBias)
        }
        return (fdInfos[fdIdx].localSubrs, fdInfos[fdIdx].localBias)
    }

    func lookupFDIndex(forGID gid: Int, in raw: RawSliceReader) -> Int? {
        let fmt = raw[fdSelectOffset]
        if fmt == 0 {
            let idx = fdSelectOffset + 1 + gid
            return idx < raw.count ? Int(raw[idx]) : nil
        }
        if fmt == 3 {
            guard fdSelectOffset + 3 <= raw.count else { return nil }
            let nRanges = (Int(raw[fdSelectOffset + 1]) << 8) | Int(raw[fdSelectOffset + 2])
            let tableStart = fdSelectOffset + 3
            guard nRanges > 0, tableStart + nRanges * 3 + 2 <= raw.count else { return nil }
            var (lo, hi) = (0, nRanges - 1)
            while lo <= hi {
                let mid = (lo + hi) >> 1
                let rec = tableStart + mid * 3
                let first = (Int(raw[rec]) << 8) | Int(raw[rec + 1])
                let nextRec = rec + 3
                let nextFirst = (Int(raw[nextRec]) << 8) | Int(raw[nextRec + 1])
                if gid < first {
                    hi = mid - 1
                } else if gid >= nextFirst {
                    lo = mid + 1
                } else {
                    return Int(raw[rec + 2])
                }
            }
        }
        return nil
    }

    func lookupCharsetCID(forGID gid: Int, in raw: RawSliceReader) -> UInt16? {
        let fmt = raw[charsetOffset]
        if fmt == 0 {
            let pos = charsetOffset + 1 + (gid - 1) * 2
            guard pos + 2 <= raw.count else { return nil }
            return (UInt16(raw[pos]) << 8) | UInt16(raw[pos + 1])
        }
        if fmt == 1 || fmt == 2 {
            let step = fmt == 1 ? 3 : 4
            var pos = charsetOffset + 1
            var curGID = 1
            while pos + step <= raw.count && curGID <= gid {
                let firstCID = (Int(raw[pos]) << 8) | Int(raw[pos + 1])
                let nLeft = fmt == 1
                    ? Int(raw[pos + 2])
                    : ((Int(raw[pos + 2]) << 8) | Int(raw[pos + 3]))
                if gid <= curGID + nLeft {
                    return UInt16(clamping: firstCID + (gid - curGID))
                }
                curGID += nLeft + 1
                pos += step
            }
        }
        return nil
    }
}

// MARK: - Adobe Type 2 CharString Virtual Machine

private struct Type2Interpreter {
    let data: Data
    let baseIndex: Int
    let tableLength: Int
    let globalSubrs: [CFFTable.ByteRange]
    let globalBias: Int
    let localSubrs: [CFFTable.ByteRange]
    let localBias: Int

    struct SEACRequest {
        let adx: Double
        let ady: Double
        let bchar: Int
        let achar: Int
    }

    var stack = [Double]()
    var transient = [Double](repeating: 0.0, count: 32)
    var segments = [CanvasPathSegment]()
    var seacComponents: SEACRequest?
    var curX = 0.0
    var curY = 0.0
    var hasOpenContour = false
    var clearedWidth = false
    var stemCount = 0
    var terminated = false
    var opCount = 0

    /// Beyond any design space; keeps repeated multiplication from overflowing the coordinates.
    private static let operandRange = -1e6...1e6
    private static let maxCallDepth = 64
    private static let maxOperations = 32_768

    @inline(__always)
    private func byte(_ off: Int) -> UInt8 {
        data[baseIndex + off]
    }

    mutating func finishOpenContour() {
        if hasOpenContour {
            segments.append(.close)
            hasOpenContour = false
        }
    }

    mutating func execute(range: CFFTable.ByteRange, depth: Int) {
        guard depth <= Self.maxCallDepth, !terminated else { return }
        var pos = range.start
        let end = min(tableLength, range.end)

        while pos < end && !terminated {
            opCount += 1
            if opCount > Self.maxOperations { terminated = true; break }
            let b0 = byte(pos)
            pos += 1

            if b0 == 28 {
                guard pos + 2 <= end else { break }
                let s16 = Int16(bitPattern: (UInt16(byte(pos)) << 8) | UInt16(byte(pos + 1)))
                pos += 2
                push(Double(s16))
            } else if b0 >= 32 {
                if let val = decodeCharStringOperand(firstByte: b0, pos: &pos, end: end) {
                    push(val)
                } else {
                    break
                }
            } else if b0 == 11 {
                return
            } else {
                dispatchOperator(b0, pos: &pos, end: end, depth: depth)
            }
        }
    }

    private mutating func push(_ value: Double) {
        guard stack.count < 256 else { return }
        stack.append(value.isFinite ? min(max(value, Self.operandRange.lowerBound), Self.operandRange.upperBound) : 0)
    }

    private func decodeCharStringOperand(firstByte b0: UInt8, pos: inout Int, end: Int) -> Double? {
        if b0 <= 246 {
            return Double(Int(b0) - 139)
        }
        if b0 <= 250 {
            guard pos < end else { return nil }
            let b1 = Int(byte(pos)); pos += 1
            return Double((Int(b0) - 247) * 256 + b1 + 108)
        }
        if b0 <= 254 {
            guard pos < end else { return nil }
            let b1 = Int(byte(pos)); pos += 1
            return Double(-(Int(b0) - 251) * 256 - b1 - 108)
        }
        guard pos + 4 <= end else { return nil }
        let u32 = (UInt32(byte(pos)) << 24) | (UInt32(byte(pos + 1)) << 16)
            | (UInt32(byte(pos + 2)) << 8) | UInt32(byte(pos + 3))
        pos += 4
        return Double(Int32(bitPattern: u32)) / 65536.0
    }

    private mutating func dispatchOperator(_ b0: UInt8, pos: inout Int, end: Int, depth: Int) {
        switch b0 {
        case 1, 3, 18, 23, 19, 20:
            applyStemOrMaskOperator(b0, pos: &pos, end: end)
        case 4, 21, 22:
            applyMoveOperator(b0)
        case 5, 6, 7:
            applyLineOperator(b0)
            stack.removeAll(keepingCapacity: true)
        case 8, 24, 25, 26, 27, 30, 31:
            applyCurveOperator(b0)
            stack.removeAll(keepingCapacity: true)
        case 10, 29:
            callSubroutine(isGlobal: b0 == 29, depth: depth)
        case 14:
            finishOpenContour()
            if stack.count >= 4 {
                let n = stack.count
                seacComponents = SEACRequest(
                    adx: stack[n - 4],
                    ady: stack[n - 3],
                    bchar: CFFTable.integer(stack[n - 2]),
                    achar: CFFTable.integer(stack[n - 1])
                )
            }
            clearedWidth = true
            stack.removeAll(keepingCapacity: true)
            terminated = true
        case 12:
            guard pos < end else { terminated = true; return }
            let b1 = byte(pos); pos += 1
            applyTwoByteOperator(b1)
        default:
            stack.removeAll(keepingCapacity: true)
        }
    }

    private mutating func applyStemOrMaskOperator(_ op: UInt8, pos: inout Int, end: Int) {
        if !stack.isEmpty {
            stemCount += stack.count / 2
            stack.removeAll(keepingCapacity: true)
        }
        clearedWidth = true
        if op == 19 || op == 20 {
            pos = min(end, pos + (stemCount + 7) / 8)
        }
    }

    private mutating func applyMoveOperator(_ op: UInt8) {
        if op == 4, let dy = stack.last {
            moveRelative(dx: 0, dy: dy)
        } else if op == 21, stack.count >= 2 {
            moveRelative(dx: stack[stack.count - 2], dy: stack[stack.count - 1])
        } else if op == 22, let dx = stack.last {
            moveRelative(dx: dx, dy: 0)
        }
        clearedWidth = true
        stack.removeAll(keepingCapacity: true)
    }

    private mutating func callSubroutine(isGlobal: Bool, depth: Int) {
        guard let rawIdx = stack.popLast() else { return }
        let table = isGlobal ? globalSubrs : localSubrs
        let bias = isGlobal ? globalBias : localBias
        let idx = CFFTable.integer(rawIdx) + bias
        if idx >= 0 && idx < table.count {
            execute(range: table[idx], depth: depth + 1)
        }
    }
}

// MARK: - Type 2 Path and Flex Construction

extension Type2Interpreter {
    mutating func moveRelative(dx: Double, dy: Double) {
        finishOpenContour()
        curX += dx
        curY += dy
        segments.append(.moveTo(x: curX, y: curY))
        hasOpenContour = true
    }

    private mutating func lineRelative(dx: Double, dy: Double) {
        if !hasOpenContour {
            segments.append(.moveTo(x: curX, y: curY))
            hasOpenContour = true
        }
        curX += dx
        curY += dy
        segments.append(.lineTo(x: curX, y: curY))
    }

    private mutating func cubicRelative(
        dx1: Double, dy1: Double,
        dx2: Double, dy2: Double,
        dx3: Double, dy3: Double
    ) {
        if !hasOpenContour {
            segments.append(.moveTo(x: curX, y: curY))
            hasOpenContour = true
        }
        let c1x = curX + dx1
        let c1y = curY + dy1
        let c2x = c1x + dx2
        let c2y = c1y + dy2
        curX = c2x + dx3
        curY = c2y + dy3
        segments.append(.cubicTo(c1x: c1x, c1y: c1y, c2x: c2x, c2y: c2y, x: curX, y: curY))
    }

    mutating func applyLineOperator(_ op: UInt8) {
        if op == 5 {
            var idx = 0
            while idx + 1 < stack.count {
                lineRelative(dx: stack[idx], dy: stack[idx + 1])
                idx += 2
            }
        } else {
            var horizontal = (op == 6)
            for val in stack {
                if horizontal {
                    lineRelative(dx: val, dy: 0)
                } else {
                    lineRelative(dx: 0, dy: val)
                }
                horizontal.toggle()
            }
        }
    }

    mutating func applyCurveOperator(_ op: UInt8) {
        switch op {
        case 8:
            var idx = 0
            while idx + 5 < stack.count {
                cubicRelative(
                    dx1: stack[idx], dy1: stack[idx + 1],
                    dx2: stack[idx + 2], dy2: stack[idx + 3],
                    dx3: stack[idx + 4], dy3: stack[idx + 5]
                )
                idx += 6
            }
        case 24:
            var idx = 0
            while idx + 7 < stack.count {
                cubicRelative(
                    dx1: stack[idx], dy1: stack[idx + 1],
                    dx2: stack[idx + 2], dy2: stack[idx + 3],
                    dx3: stack[idx + 4], dy3: stack[idx + 5]
                )
                idx += 6
            }
            if idx + 1 < stack.count { lineRelative(dx: stack[idx], dy: stack[idx + 1]) }
        case 25:
            var idx = 0
            while idx + 7 < stack.count {
                lineRelative(dx: stack[idx], dy: stack[idx + 1])
                idx += 2
            }
            if idx + 5 < stack.count {
                cubicRelative(
                    dx1: stack[idx], dy1: stack[idx + 1],
                    dx2: stack[idx + 2], dy2: stack[idx + 3],
                    dx3: stack[idx + 4], dy3: stack[idx + 5]
                )
            }
        case 26:
            applyVVCurve()
        case 27:
            applyHHCurve()
        case 30, 31:
            applyAlternatingHVCurve(startsHorizontal: op == 31)
        default:
            break
        }
    }

    private mutating func applyHHCurve() {
        var idx = 0
        var firstDY = 0.0
        if stack.count % 4 == 1 {
            firstDY = stack[0]
            idx = 1
        }
        while idx + 3 < stack.count {
            cubicRelative(
                dx1: stack[idx], dy1: firstDY,
                dx2: stack[idx + 1], dy2: stack[idx + 2],
                dx3: stack[idx + 3], dy3: 0
            )
            firstDY = 0.0
            idx += 4
        }
    }

    private mutating func applyVVCurve() {
        var idx = 0
        var firstDX = 0.0
        if stack.count % 4 == 1 {
            firstDX = stack[0]
            idx = 1
        }
        while idx + 3 < stack.count {
            cubicRelative(
                dx1: firstDX, dy1: stack[idx],
                dx2: stack[idx + 1], dy2: stack[idx + 2],
                dx3: 0, dy3: stack[idx + 3]
            )
            firstDX = 0.0
            idx += 4
        }
    }

    private mutating func applyAlternatingHVCurve(startsHorizontal: Bool) {
        var idx = 0
        var horizontal = startsHorizontal
        while idx + 3 < stack.count {
            let extra = (stack.count - idx == 5) ? stack[idx + 4] : 0.0
            if horizontal {
                cubicRelative(
                    dx1: stack[idx], dy1: 0,
                    dx2: stack[idx + 1], dy2: stack[idx + 2],
                    dx3: extra, dy3: stack[idx + 3]
                )
            } else {
                cubicRelative(
                    dx1: 0, dy1: stack[idx],
                    dx2: stack[idx + 1], dy2: stack[idx + 2],
                    dx3: stack[idx + 3], dy3: extra
                )
            }
            idx += (stack.count - idx == 5) ? 5 : 4
            horizontal.toggle()
        }
    }

    mutating func applyTwoByteOperator(_ b1: UInt8) {
        switch b1 {
        case 34 where stack.count >= 7:
            let dy = stack[2]
            cubicRelative(dx1: stack[0], dy1: 0, dx2: stack[1], dy2: dy, dx3: stack[3], dy3: 0)
            cubicRelative(dx1: stack[4], dy1: 0, dx2: stack[5], dy2: -dy, dx3: stack[6], dy3: 0)
            stack.removeAll(keepingCapacity: true)
        case 35 where stack.count >= 12:
            cubicRelative(dx1: stack[0], dy1: stack[1], dx2: stack[2], dy2: stack[3], dx3: stack[4], dy3: stack[5])
            cubicRelative(dx1: stack[6], dy1: stack[7], dx2: stack[8], dy2: stack[9], dx3: stack[10], dy3: stack[11])
            stack.removeAll(keepingCapacity: true)
        case 36 where stack.count >= 9:
            let lastDY = -(stack[1] + stack[3] + stack[7])
            cubicRelative(dx1: stack[0], dy1: stack[1], dx2: stack[2], dy2: stack[3], dx3: stack[4], dy3: 0)
            cubicRelative(dx1: stack[5], dy1: 0, dx2: stack[6], dy2: stack[7], dx3: stack[8], dy3: lastDY)
            stack.removeAll(keepingCapacity: true)
        case 37 where stack.count >= 11:
            let sumX = stack[0] + stack[2] + stack[4] + stack[6] + stack[8]
            let sumY = stack[1] + stack[3] + stack[5] + stack[7] + stack[9]
            let (dx6, dy6) = abs(sumX) > abs(sumY) ? (stack[10], -sumY) : (-sumX, stack[10])
            cubicRelative(dx1: stack[0], dy1: stack[1], dx2: stack[2], dy2: stack[3], dx3: stack[4], dy3: stack[5])
            cubicRelative(dx1: stack[6], dy1: stack[7], dx2: stack[8], dy2: stack[9], dx3: dx6, dy3: dy6)
            stack.removeAll(keepingCapacity: true)
        default:
            applyArithmeticTwoByteOperator(b1)
        }
    }

    private mutating func applyArithmeticTwoByteOperator(_ b1: UInt8) {
        switch b1 {
        case 5, 9, 14, 18, 21, 26, 27, 29:
            applyUnaryStackOp(b1)
        case 3, 4, 10, 11, 12, 15, 20, 24, 28, 30:
            applyBinaryStackOp(b1)
        case 22:
            guard stack.count >= 4,
                  let v2 = stack.popLast(), let v1 = stack.popLast(),
                  let s2 = stack.popLast(), let s1 = stack.popLast() else { return }
            push(v1 <= v2 ? s1 : s2)
        case 23:
            push(1.0)
        default:
            stack.removeAll(keepingCapacity: true)
        }
    }

    private mutating func applyUnaryStackOp(_ op: UInt8) {
        if op == 27 {
            if let top = stack.last { push(top) }
            return
        }
        guard let a = stack.popLast() else { return }
        switch op {
        case 5: push(a == 0.0 ? 1.0 : 0.0)
        case 9: push(abs(a))
        case 14: push(-a)
        case 21:
            let idx = CFFTable.integer(a)
            push((0..<transient.count).contains(idx) ? transient[idx] : 0.0)
        case 26: push(a > 0 ? a.squareRoot() : 0)
        case 29:
            let k = max(0, CFFTable.integer(a))
            if k < stack.count { push(stack[stack.count - 1 - k]) }
        default: break
        }
    }

    private mutating func applyBinaryStackOp(_ op: UInt8) {
        guard stack.count >= 2 else { return }
        if op == 28 {
            stack.swapAt(stack.count - 1, stack.count - 2)
            return
        }
        guard let b = stack.popLast(), let a = stack.popLast() else { return }
        switch op {
        case 3: push((a != 0.0 && b != 0.0) ? 1.0 : 0.0)
        case 4: push((a != 0.0 || b != 0.0) ? 1.0 : 0.0)
        case 10: push(a + b)
        case 11: push(a - b)
        case 12: push(abs(b) > 1e-12 ? (a / b) : 0)
        case 15: push(a == b ? 1.0 : 0.0)
        case 20:
            let idx = CFFTable.integer(b)
            if (0..<transient.count).contains(idx) { transient[idx] = a }
        case 24: push(a * b)
        case 30:
            let count = CFFTable.integer(a)
            let shift = CFFTable.integer(b)
            guard count > 1, stack.count >= count else { return }
            let start = stack.count - count
            let window = Array(stack[start..<stack.count])
            let mod = ((shift % count) + count) % count
            for idx in 0..<count {
                stack[start + ((idx + mod) % count)] = window[idx]
            }
        default: break
        }
    }
}
