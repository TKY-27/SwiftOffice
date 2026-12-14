import Foundation

// MARK: - DEFLATE & Zlib Encoder (Bounded Ring-Buffer LZ77 + Dynamic/Fixed/Stored)

extension PureDeflateCodec {
    public static func deflate(_ data: Data) -> Data {
        data.withTypedUnsafeBytes { (buffer: UnsafeRawBufferPointer) in
            let stored = encodeStoredBlocks(buffer)
            if buffer.isEmpty {
                let fixedEmpty = encodeEmptyFixedBlock()
                return fixedEmpty.count <= stored.count ? fixedEmpty : stored
            }
            let tokens = tokenizeLZ77(buffer)
            let fixed = encodeFixedHuffmanTokens(tokens, capacityHint: max(16, buffer.count / 2))
            var best = fixed.count <= stored.count ? fixed : stored
            if let dynamic = encodeDynamicHuffmanTokens(tokens, capacityHint: max(16, best.count)) {
                if dynamic.count < best.count {
                    best = dynamic
                }
            }
            return best
        }
    }

    public static func zlibCompress(_ data: Data) -> Data {
        let payload = deflate(data)
        let adler = PureAdler32.checksum(data)
        var result = Data(capacity: payload.count + 6)
        result.append(0x78)
        result.append(0x9C)
        result.append(payload)
        result.append(UInt8((adler >> 24) & 0xFF))
        result.append(UInt8((adler >> 16) & 0xFF))
        result.append(UInt8((adler >> 8) & 0xFF))
        result.append(UInt8(adler & 0xFF))
        return result
    }

    private static func encodeStoredBlocks(_ buffer: UnsafeRawBufferPointer) -> Data {
        if buffer.isEmpty {
            return Data([0x01, 0x00, 0x00, 0xFF, 0xFF])
        }

        let maxBlock = 65_535
        let blockCount = (buffer.count + maxBlock - 1) / maxBlock
        var output = Data(capacity: buffer.count + blockCount * 5)
        var offset = 0

        while offset < buffer.count {
            let chunkLen = min(maxBlock, buffer.count - offset)
            let isFinal = (offset + chunkLen) == buffer.count
            let len16 = UInt16(chunkLen)
            let nlen16 = ~len16

            output.append(isFinal ? 0x01 : 0x00)
            output.append(UInt8(len16 & 0xFF))
            output.append(UInt8((len16 >> 8) & 0xFF))
            output.append(UInt8(nlen16 & 0xFF))
            output.append(UInt8((nlen16 >> 8) & 0xFF))

            let slice = UnsafeRawBufferPointer(rebasing: buffer[offset..<(offset + chunkLen)])
            if let base = slice.baseAddress {
                output.append(base.assumingMemoryBound(to: UInt8.self), count: chunkLen)
            }
            offset += chunkLen
        }
        return output
    }

    private static func encodeEmptyFixedBlock() -> Data {
        var writer = BitWriter(capacity: 4)
        writer.writeBits(1, count: 1)
        writer.writeBits(1, count: 2)
        writeFixedLiteralOrLength(256, to: &writer)
        writer.flushToByteBoundary()
        return Data(writer.bytes)
    }

    /// Packed LZ77 token: bit 31 == 0 -> literal `0...255`;
    /// bit 31 == 1 -> `0x8000_0000 | (UInt32(distance) << 9) | UInt32(length)`.
    private static func tokenizeLZ77(_ buffer: UnsafeRawBufferPointer) -> [UInt32] {
        let total = buffer.count
        var tokens: [UInt32] = []
        tokens.reserveCapacity(max(16, total / 2))

        let windowSize = 32_768
        let windowMask = windowSize - 1
        let hashBuckets = 8_192
        let hashMask = hashBuckets - 1
        let maxChainLength = 48

        // Fixed 32,768-slot ring buffer (256 KB max) regardless of input size.
        var head = [Int](repeating: -1, count: hashBuckets)
        var prev = [Int](repeating: -1, count: windowSize)
        var pos = 0

        while pos < total {
            var bestLen = 0
            var bestDist = 0

            if pos + 2 < total {
                let hash = hashTriplet(buffer, at: pos, mask: hashMask)
                var candidate = head[hash]
                prev[pos & windowMask] = candidate
                head[hash] = pos

                var chainSteps = 0
                let maxMatch = min(258, total - pos)
                while candidate >= 0, (pos - candidate) <= windowSize, chainSteps < maxChainLength {
                    if buffer[candidate + bestLen] == buffer[pos + bestLen] {
                        let matchLen = measureMatch(buffer, lhs: candidate, rhs: pos, limit: maxMatch)
                        if matchLen >= 3, matchLen > bestLen {
                            bestLen = matchLen
                            bestDist = pos - candidate
                            if bestLen == maxMatch {
                                break
                            }
                        }
                    }
                    candidate = prev[candidate & windowMask]
                    chainSteps += 1
                }
            }

            if bestLen >= 3 {
                tokens.append(0x8000_0000 | (UInt32(bestDist) << 9) | UInt32(bestLen))
                let nextPos = pos + bestLen
                var insertPos = pos + 1
                while insertPos < nextPos {
                    if insertPos + 2 < total {
                        let subHash = hashTriplet(buffer, at: insertPos, mask: hashMask)
                        prev[insertPos & windowMask] = head[subHash]
                        head[subHash] = insertPos
                    }
                    insertPos += 1
                }
                pos = nextPos
            } else {
                tokens.append(UInt32(buffer[pos]))
                pos += 1
            }
        }
        return tokens
    }

    private static func encodeFixedHuffmanTokens(_ tokens: [UInt32], capacityHint: Int) -> Data {
        var writer = BitWriter(capacity: capacityHint)
        writer.writeBits(1, count: 1) // BFINAL = 1
        writer.writeBits(1, count: 2) // BTYPE = 01 (Fixed Huffman)

        for tok in tokens {
            if (tok & 0x8000_0000) == 0 {
                writeFixedLiteralOrLength(Int(tok), to: &writer)
            } else {
                let length = Int(tok & 0x1FF)
                let distance = Int((tok >> 9) & 0xFFFF)
                writeFixedMatch(length: length, distance: distance, to: &writer)
            }
        }

        writeFixedLiteralOrLength(256, to: &writer)
        writer.flushToByteBoundary()
        return Data(writer.bytes)
    }

    private struct DynamicBlockPlan {
        let hlit: Int
        let hdist: Int
        let hclen: Int
        let litLengths: [Int]
        let litCodes: [Int]
        let distLengths: [Int]
        let distCodes: [Int]
        let clLengths: [Int]
        let clCodes: [Int]
        let rleTokens: [HuffmanEncoderTree.RLEItem]
    }

    private static func encodeDynamicHuffmanTokens(_ tokens: [UInt32], capacityHint: Int) -> Data? {
        guard tokens.count >= 32 else { return nil }
        let plan = buildDynamicBlockPlan(tokens)

        var writer = BitWriter(capacity: capacityHint)
        writer.writeBits(1, count: 1) // BFINAL = 1
        writer.writeBits(2, count: 2) // BTYPE = 10 (Dynamic Huffman)
        writer.writeBits(plan.hlit - 257, count: 5)
        writer.writeBits(plan.hdist - 1, count: 5)
        writer.writeBits(plan.hclen - 4, count: 4)

        for idx in 0..<plan.hclen {
            writer.writeBits(plan.clLengths[codeLengthOrder[idx]], count: 3)
        }
        for item in plan.rleTokens {
            let sym = item.symbol
            writer.writeHuffmanCode(plan.clCodes[sym], length: plan.clLengths[sym])
            if item.extraBits > 0 {
                writer.writeBits(item.extraValue, count: item.extraBits)
            }
        }

        writeDynamicTokenPayload(tokens, plan: plan, to: &writer)
        writer.writeHuffmanCode(plan.litCodes[256], length: plan.litLengths[256])
        writer.flushToByteBoundary()
        return Data(writer.bytes)
    }

    private static func buildDynamicBlockPlan(_ tokens: [UInt32]) -> DynamicBlockPlan {
        var litFreq = [Int](repeating: 0, count: 286)
        var distFreq = [Int](repeating: 0, count: 30)
        litFreq[256] = 1

        for tok in tokens {
            if (tok & 0x8000_0000) == 0 {
                litFreq[Int(tok)] += 1
            } else {
                let length = Int(tok & 0x1FF)
                let distance = Int((tok >> 9) & 0xFFFF)
                let lenIdx = findTableIndex(value: length, bases: lengthBases)
                let distIdx = findTableIndex(value: distance, bases: distanceBases)
                litFreq[257 + lenIdx] += 1
                distFreq[distIdx] += 1
            }
        }

        ensureMinimumTwoActiveSymbols(&distFreq)

        let litLengths = HuffmanEncoderTree.buildCodeLengths(frequencies: litFreq, maxBits: 15)
        let distLengths = HuffmanEncoderTree.buildCodeLengths(frequencies: distFreq, maxBits: 15)

        var hlit = 286
        while hlit > 257 && litLengths[hlit - 1] == 0 { hlit -= 1 }
        var hdist = 30
        while hdist > 1 && distLengths[hdist - 1] == 0 { hdist -= 1 }

        var combined: [Int] = []
        combined.reserveCapacity(hlit + hdist)
        combined.append(contentsOf: litLengths[0..<hlit])
        combined.append(contentsOf: distLengths[0..<hdist])

        let rleTokens = HuffmanEncoderTree.rleEncodeLengths(combined)
        var clFreq = [Int](repeating: 0, count: 19)
        for item in rleTokens { clFreq[item.symbol] += 1 }
        ensureMinimumTwoActiveSymbols(&clFreq)

        let clLengths = HuffmanEncoderTree.buildCodeLengths(frequencies: clFreq, maxBits: 7)
        var hclen = 19
        while hclen > 4 && clLengths[codeLengthOrder[hclen - 1]] == 0 { hclen -= 1 }

        return DynamicBlockPlan(
            hlit: hlit,
            hdist: hdist,
            hclen: hclen,
            litLengths: litLengths,
            litCodes: HuffmanEncoderTree.canonicalCodes(lengths: litLengths),
            distLengths: distLengths,
            distCodes: HuffmanEncoderTree.canonicalCodes(lengths: distLengths),
            clLengths: clLengths,
            clCodes: HuffmanEncoderTree.canonicalCodes(lengths: clLengths),
            rleTokens: rleTokens
        )
    }

    private static func ensureMinimumTwoActiveSymbols(_ frequencies: inout [Int]) {
        var active = frequencies.reduce(0) { $0 + ($1 > 0 ? 1 : 0) }
        for idx in 0..<2 where active < 2 && frequencies[idx] == 0 {
            frequencies[idx] = 1
            active += 1
        }
    }

    private static func writeDynamicTokenPayload(
        _ tokens: [UInt32],
        plan: DynamicBlockPlan,
        to writer: inout BitWriter
    ) {
        for tok in tokens {
            if (tok & 0x8000_0000) == 0 {
                let sym = Int(tok)
                writer.writeHuffmanCode(plan.litCodes[sym], length: plan.litLengths[sym])
            } else {
                let length = Int(tok & 0x1FF)
                let distance = Int((tok >> 9) & 0xFFFF)
                let lenIdx = findTableIndex(value: length, bases: lengthBases)
                let litSym = 257 + lenIdx
                writer.writeHuffmanCode(plan.litCodes[litSym], length: plan.litLengths[litSym])
                let extraLen = lengthExtraBits[lenIdx]
                if extraLen > 0 {
                    writer.writeBits(length - lengthBases[lenIdx], count: extraLen)
                }
                let distIdx = findTableIndex(value: distance, bases: distanceBases)
                writer.writeHuffmanCode(plan.distCodes[distIdx], length: plan.distLengths[distIdx])
                let extraDist = distanceExtraBits[distIdx]
                if extraDist > 0 {
                    writer.writeBits(distance - distanceBases[distIdx], count: extraDist)
                }
            }
        }
    }

    private static func hashTriplet(_ buffer: UnsafeRawBufferPointer, at pos: Int, mask: Int) -> Int {
        let byte0 = Int(buffer[pos])
        let byte1 = Int(buffer[pos + 1])
        let byte2 = Int(buffer[pos + 2])
        return ((byte0 << 10) ^ (byte1 << 5) ^ byte2) & mask
    }

    private static func measureMatch(
        _ buffer: UnsafeRawBufferPointer,
        lhs: Int,
        rhs: Int,
        limit: Int
    ) -> Int {
        var len = 0
        while len < limit, buffer[lhs + len] == buffer[rhs + len] {
            len += 1
        }
        return len
    }

    private static func writeFixedLiteralOrLength(_ symbol: Int, to writer: inout BitWriter) {
        switch symbol {
        case 0...143:
            writer.writeHuffmanCode(0x30 + symbol, length: 8)
        case 144...255:
            writer.writeHuffmanCode(0x190 + (symbol - 144), length: 9)
        case 256...279:
            writer.writeHuffmanCode(symbol - 256, length: 7)
        default:
            writer.writeHuffmanCode(0xC0 + (symbol - 280), length: 8)
        }
    }

    private static func writeFixedMatch(length: Int, distance: Int, to writer: inout BitWriter) {
        let lenIdx = findTableIndex(value: length, bases: lengthBases)
        writeFixedLiteralOrLength(257 + lenIdx, to: &writer)
        let extraLenBits = lengthExtraBits[lenIdx]
        if extraLenBits > 0 {
            writer.writeBits(length - lengthBases[lenIdx], count: extraLenBits)
        }

        let distIdx = findTableIndex(value: distance, bases: distanceBases)
        writer.writeHuffmanCode(distIdx, length: 5)
        let extraDistBits = distanceExtraBits[distIdx]
        if extraDistBits > 0 {
            writer.writeBits(distance - distanceBases[distIdx], count: extraDistBits)
        }
    }

    private static func findTableIndex(value: Int, bases: [Int]) -> Int {
        var low = 0
        var high = bases.count - 1
        while low < high {
            let mid = (low + high + 1) / 2
            if bases[mid] <= value {
                low = mid
            } else {
                high = mid - 1
            }
        }
        return low
    }
}

// MARK: - Length-Limited Canonical Huffman Encoder Helpers

private enum HuffmanEncoderTree {
    struct RLEItem {
        let symbol: Int
        let extraBits: Int
        let extraValue: Int
    }

    static func buildCodeLengths(frequencies: [Int], maxBits: Int) -> [Int] {
        var active: [(symbol: Int, freq: Int)] = []
        active.reserveCapacity(frequencies.count)
        for (sym, freq) in frequencies.enumerated() where freq > 0 {
            active.append((sym, freq))
        }
        var lengths = [Int](repeating: 0, count: frequencies.count)
        if active.isEmpty { return lengths }
        if active.count == 1 {
            lengths[active[0].symbol] = 1
            return lengths
        }

        active.sort { lhs, rhs in
            lhs.freq != rhs.freq ? lhs.freq < rhs.freq : lhs.symbol < rhs.symbol
        }

        let leafCount = active.count
        let parent = buildParentLinks(sortedFrequencies: active.map(\.freq))

        var blCount = [Int](repeating: 0, count: maxBits + 1)
        for idx in 0..<leafCount {
            var depth = 0
            var cur = idx
            while parent[cur] != -1 {
                depth += 1
                cur = parent[cur]
            }
            let clamped = min(depth, maxBits)
            blCount[clamped] += 1
        }

        redistributeKraftOverflow(&blCount, maxBits: maxBits)

        // Assign longest code lengths to least-frequent active symbols first.
        var leafIndex = 0
        for bits in stride(from: maxBits, through: 1, by: -1) {
            let count = blCount[bits]
            for _ in 0..<count where leafIndex < leafCount {
                lengths[active[leafIndex].symbol] = bits
                leafIndex += 1
            }
        }
        return lengths
    }

    private static func buildParentLinks(sortedFrequencies: [Int]) -> [Int] {
        let leafCount = sortedFrequencies.count
        let nodeCapacity = leafCount * 2 - 1
        var parent = [Int](repeating: -1, count: nodeCapacity)
        var nodeFreq = [Int](repeating: 0, count: nodeCapacity)
        for idx in 0..<leafCount {
            nodeFreq[idx] = sortedFrequencies[idx]
        }

        var leafCursor = 0
        var internalCursor = leafCount
        var nextInternal = leafCount

        for _ in 0..<(leafCount - 1) {
            let first = popSmallestNode(
                leafCursor: &leafCursor,
                internalCursor: &internalCursor,
                leafCount: leafCount,
                nextInternal: nextInternal,
                nodeFreq: nodeFreq
            )
            let second = popSmallestNode(
                leafCursor: &leafCursor,
                internalCursor: &internalCursor,
                leafCount: leafCount,
                nextInternal: nextInternal,
                nodeFreq: nodeFreq
            )
            nodeFreq[nextInternal] = nodeFreq[first] + nodeFreq[second]
            parent[first] = nextInternal
            parent[second] = nextInternal
            nextInternal += 1
        }
        return parent
    }

    private static func popSmallestNode(
        leafCursor: inout Int,
        internalCursor: inout Int,
        leafCount: Int,
        nextInternal: Int,
        nodeFreq: [Int]
    ) -> Int {
        let pickLeaf = leafCursor < leafCount
            && (internalCursor >= nextInternal || nodeFreq[leafCursor] <= nodeFreq[internalCursor])
        if pickLeaf {
            defer { leafCursor += 1 }
            return leafCursor
        }
        defer { internalCursor += 1 }
        return internalCursor
    }

    private static func redistributeKraftOverflow(_ blCount: inout [Int], maxBits: Int) {
        let fullSpace = 1 << maxBits
        var usedSpace = 0
        for bits in 1...maxBits {
            usedSpace += blCount[bits] << (maxBits - bits)
        }

        // Exact Kraft redistribution: each iteration preserves leafCount and reduces usedSpace by 1.
        while usedSpace > fullSpace {
            var bits = maxBits - 1
            while bits > 0 && blCount[bits] == 0 {
                bits -= 1
            }
            if bits == 0 { break }
            blCount[bits] -= 1
            blCount[bits + 1] += 2
            blCount[maxBits] -= 1
            usedSpace -= 1
        }
    }

    static func canonicalCodes(lengths: [Int]) -> [Int] {
        var blCount = [Int](repeating: 0, count: 16)
        for len in lengths where len > 0 {
            blCount[len] += 1
        }
        var nextCode = [Int](repeating: 0, count: 16)
        var code = 0
        for bits in 1...15 {
            code = (code + blCount[bits - 1]) << 1
            nextCode[bits] = code
        }
        var codes = [Int](repeating: 0, count: lengths.count)
        for (sym, len) in lengths.enumerated() where len > 0 {
            codes[sym] = nextCode[len]
            nextCode[len] += 1
        }
        return codes
    }

    static func rleEncodeLengths(_ lengths: [Int]) -> [RLEItem] {
        var result: [RLEItem] = []
        result.reserveCapacity(lengths.count)
        var idx = 0
        while idx < lengths.count {
            let val = lengths[idx]
            var run = 1
            while idx + run < lengths.count && lengths[idx + run] == val {
                run += 1
            }
            if val == 0 {
                var rem = run
                while rem >= 11 {
                    let step = min(rem, 138)
                    result.append(RLEItem(symbol: 18, extraBits: 7, extraValue: step - 11))
                    rem -= step
                }
                if rem >= 3 {
                    result.append(RLEItem(symbol: 17, extraBits: 3, extraValue: rem - 3))
                    rem = 0
                }
                for _ in 0..<rem {
                    result.append(RLEItem(symbol: 0, extraBits: 0, extraValue: 0))
                }
            } else {
                result.append(RLEItem(symbol: val, extraBits: 0, extraValue: 0))
                var rem = run - 1
                while rem >= 3 {
                    let step = min(rem, 6)
                    result.append(RLEItem(symbol: 16, extraBits: 2, extraValue: step - 3))
                    rem -= step
                }
                for _ in 0..<rem {
                    result.append(RLEItem(symbol: val, extraBits: 0, extraValue: 0))
                }
            }
            idx += run
        }
        return result
    }
}

private struct BitWriter {
    var bytes: [UInt8]
    var bitBuffer: UInt64 = 0
    var bitCount: Int = 0

    init(capacity: Int) {
        self.bytes = []
        self.bytes.reserveCapacity(capacity)
    }

    mutating func writeBits(_ value: Int, count: Int) {
        let mask: UInt64 = count == 64 ? UInt64.max : ((1 << count) - 1)
        bitBuffer |= (UInt64(value) & mask) << bitCount
        bitCount += count
        while bitCount >= 8 {
            bytes.append(UInt8(bitBuffer & 0xFF))
            bitBuffer >>= 8
            bitCount -= 8
        }
    }

    mutating func writeHuffmanCode(_ code: Int, length: Int) {
        let reversed = PureDeflateCodec.reverseBits(code, count: length)
        writeBits(reversed, count: length)
    }

    mutating func flushToByteBoundary() {
        if bitCount > 0 {
            bytes.append(UInt8(bitBuffer & 0xFF))
            bitBuffer = 0
            bitCount = 0
        }
    }
}
