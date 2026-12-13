import Foundation

// MARK: - Checksums

public enum PureCRC32: Sendable {
    private static let lookupTable: [UInt32] = (0..<256).map { index in
        var crc = UInt32(index)
        for _ in 0..<8 {
            if (crc & 1) != 0 {
                crc = (crc >> 1) ^ 0xEDB8_8320
            } else {
                crc >>= 1
            }
        }
        return crc
    }

    public static func checksum(_ data: Data) -> UInt32 {
        data.withUnsafeBytes { buffer in
            checksum(buffer, initial: 0)
        }
    }

    public static func checksum(_ buffer: UnsafeRawBufferPointer, initial: UInt32 = 0) -> UInt32 {
        var crc = ~initial
        for idx in 0..<buffer.count {
            let byte = buffer[idx]
            let tableIndex = Int((crc ^ UInt32(byte)) & 0xFF)
            crc = (crc >> 8) ^ lookupTable[tableIndex]
        }
        return ~crc
    }
}

public enum PureAdler32: Sendable {
    private static let modulus: UInt32 = 65_521
    private static let chunkSize: Int = 5_552

    public static func checksum(_ data: Data) -> UInt32 {
        data.withUnsafeBytes { buffer in
            checksum(buffer, initial: 1)
        }
    }

    public static func checksum(_ buffer: UnsafeRawBufferPointer) -> UInt32 {
        checksum(buffer, initial: 1)
    }

    public static func checksum(_ buffer: UnsafeRawBufferPointer, initial: UInt32) -> UInt32 {
        var sum1 = initial & 0xFFFF
        var sum2 = (initial >> 16) & 0xFFFF
        var offset = 0
        let total = buffer.count

        while offset < total {
            let end = min(offset + chunkSize, total)
            while offset < end {
                sum1 &+= UInt32(buffer[offset])
                sum2 &+= sum1
                offset += 1
            }
            sum1 %= modulus
            sum2 %= modulus
        }
        return (sum2 << 16) | sum1
    }
}

// MARK: - DEFLATE & Zlib Codec

public enum PureDeflateCodec: Sendable {
    private static let ratioGraceThreshold = 65_536

    private static let lengthBases: [Int] = [
        3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31,
        35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258
    ]

    private static let lengthExtraBits: [Int] = [
        0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2,
        3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0
    ]

    private static let distanceBases: [Int] = [
        1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193,
        257, 385, 513, 769, 1025, 1537, 2049, 3073, 4097, 6145, 8193, 12_289, 16_385, 24_577
    ]

    private static let distanceExtraBits: [Int] = [
        0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6,
        7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13
    ]

    private static let codeLengthOrder: [Int] = [
        16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15
    ]

    private static let fixedLiteralTable: HuffmanTable = buildFixedLiteralTable()
    private static let fixedDistanceTable: HuffmanTable = buildFixedDistanceTable()

    // MARK: Public API

    public static func inflate(
        _ data: Data,
        maxUncompressedSize: Int = SecurityLimits.standard.maxEntryUncompressedSize,
        maxCompressionRatio: Int = SecurityLimits.standard.maxCompressionRatio
    ) throws(OfficeError) -> Data {
        do {
            return try data.withUnsafeBytes { buffer in
                try inflate(
                    buffer,
                    maxUncompressedSize: maxUncompressedSize,
                    maxCompressionRatio: maxCompressionRatio
                )
            }
        } catch let officeError as OfficeError {
            throw officeError
        } catch {
            throw .ioError(error.localizedDescription)
        }
    }

    public static func inflate(
        _ buffer: UnsafeRawBufferPointer,
        maxUncompressedSize: Int = SecurityLimits.standard.maxEntryUncompressedSize,
        maxCompressionRatio: Int = SecurityLimits.standard.maxCompressionRatio
    ) throws(OfficeError) -> Data {
        guard maxUncompressedSize >= 0 else {
            throw .securityLimitExceeded("Invalid negative maxUncompressedSize: \(maxUncompressedSize)")
        }
        guard !buffer.isEmpty else {
            throw .invalidArchive("Empty DEFLATE stream")
        }

        var reader = BitReader(buffer: buffer)
        var sink = OutputSink(
            compressedSize: buffer.count,
            maxUncompressedSize: maxUncompressedSize,
            maxCompressionRatio: maxCompressionRatio
        )

        var isFinalBlock = false
        while !isFinalBlock {
            isFinalBlock = try reader.readBits(1) == 1
            let blockType = try reader.readBits(2)

            switch blockType {
            case 0:
                try inflateStoredBlock(reader: &reader, sink: &sink)
            case 1:
                try inflateHuffmanBlock(
                    reader: &reader,
                    literalTable: fixedLiteralTable,
                    distanceTable: fixedDistanceTable,
                    sink: &sink
                )
            case 2:
                let tables = try decodeDynamicTables(reader: &reader)
                try inflateHuffmanBlock(
                    reader: &reader,
                    literalTable: tables.literalTable,
                    distanceTable: tables.distanceTable,
                    sink: &sink
                )
            default:
                throw .invalidArchive("Invalid DEFLATE block type 11")
            }
        }

        return Data(sink.bytes)
    }

    public static func deflate(_ data: Data) -> Data {
        data.withUnsafeBytes { buffer in
            let stored = encodeStoredBlocks(buffer)
            let compressed = encodeFixedHuffmanLZ77(buffer)
            return compressed.count <= stored.count ? compressed : stored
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

    public static func zlibDecompress(
        _ data: Data,
        maxUncompressedSize: Int = SecurityLimits.standard.maxEntryUncompressedSize,
        maxCompressionRatio: Int = SecurityLimits.standard.maxCompressionRatio
    ) throws(OfficeError) -> Data {
        do {
            return try data.withUnsafeBytes { buffer in
                try zlibDecompressBuffer(
                    buffer,
                    maxUncompressedSize: maxUncompressedSize,
                    maxCompressionRatio: maxCompressionRatio
                )
            }
        } catch let officeError as OfficeError {
            throw officeError
        } catch {
            throw .ioError(error.localizedDescription)
        }
    }

    // MARK: Zlib Internal

    private static func zlibDecompressBuffer(
        _ buffer: UnsafeRawBufferPointer,
        maxUncompressedSize: Int,
        maxCompressionRatio: Int
    ) throws(OfficeError) -> Data {
        guard buffer.count >= 6 else {
            throw .invalidArchive("Truncated zlib stream")
        }

        let cmf = buffer[0]
        let flg = buffer[1]
        let method = cmf & 0x0F
        let windowInfo = cmf >> 4
        let headerWord = (UInt16(cmf) << 8) | UInt16(flg)

        guard method == 8, windowInfo <= 7, headerWord.isMultiple(of: 31) else {
            throw .invalidArchive("Invalid zlib header")
        }
        guard (flg & 0x20) == 0 else {
            throw .invalidArchive("Zlib preset dictionary is not supported")
        }

        let deflateSlice = UnsafeRawBufferPointer(rebasing: buffer[2..<(buffer.count - 4)])
        let decompressed = try inflate(
            deflateSlice,
            maxUncompressedSize: maxUncompressedSize,
            maxCompressionRatio: maxCompressionRatio
        )

        let trailerOffset = buffer.count - 4
        let expectedAdler = (UInt32(buffer[trailerOffset]) << 24)
            | (UInt32(buffer[trailerOffset + 1]) << 16)
            | (UInt32(buffer[trailerOffset + 2]) << 8)
            | UInt32(buffer[trailerOffset + 3])

        let actualAdler = PureAdler32.checksum(decompressed)
        guard actualAdler == expectedAdler else {
            throw .invalidArchive("Zlib Adler-32 checksum mismatch")
        }
        return decompressed
    }

    // MARK: Inflate Helpers

    private static func inflateStoredBlock(
        reader: inout BitReader,
        sink: inout OutputSink
    ) throws(OfficeError) {
        reader.alignToByte()
        let blockLen = try reader.readUInt16LE()
        let invertedLen = try reader.readUInt16LE()
        guard blockLen == (~invertedLen & 0xFFFF) else {
            throw .invalidArchive("Stored DEFLATE block LEN/NLEN mismatch")
        }
        let length = Int(blockLen)
        try reader.copyBytes(count: length, into: &sink)
    }

    private static func inflateHuffmanBlock(
        reader: inout BitReader,
        literalTable: HuffmanTable,
        distanceTable: HuffmanTable,
        sink: inout OutputSink
    ) throws(OfficeError) {
        while true {
            let symbol = try reader.decodeSymbol(using: literalTable)
            if symbol < 256 {
                try sink.appendLiteral(UInt8(symbol))
            } else if symbol == 256 {
                return
            } else if symbol <= 285 {
                let lengthIndex = symbol - 257
                let extraLenBits = lengthExtraBits[lengthIndex]
                let extraLen = extraLenBits > 0 ? try reader.readBits(extraLenBits) : 0
                let matchLength = lengthBases[lengthIndex] + extraLen

                let distSymbol = try reader.decodeSymbol(using: distanceTable)
                guard distSymbol < 30 else {
                    throw .invalidArchive("Invalid DEFLATE distance symbol \(distSymbol)")
                }
                let extraDistBits = distanceExtraBits[distSymbol]
                let extraDist = extraDistBits > 0 ? try reader.readBits(extraDistBits) : 0
                let distance = distanceBases[distSymbol] + extraDist

                try sink.appendMatch(length: matchLength, distance: distance)
            } else {
                throw .invalidArchive("Invalid DEFLATE literal/length symbol \(symbol)")
            }
        }
    }

    private static func decodeDynamicTables(reader: inout BitReader) throws(OfficeError) -> DynamicTables {
        let hlit = try reader.readBits(5) + 257
        let hdist = try reader.readBits(5) + 1
        let hclen = try reader.readBits(4) + 4

        guard hlit <= 286, hdist <= 30 else {
            throw .invalidArchive("Dynamic DEFLATE HLIT/HDIST count out of range")
        }

        var codeLengthLengths = [Int](repeating: 0, count: 19)
        for idx in 0..<hclen {
            codeLengthLengths[codeLengthOrder[idx]] = try reader.readBits(3)
        }

        let codeLengthTable = try HuffmanTable.build(lengths: codeLengthLengths, allowEmpty: false)
        let combinedLengths = try decodeCodeLengths(
            reader: &reader,
            codeLengthTable: codeLengthTable,
            totalCount: hlit + hdist
        )

        let literalLengths = Array(combinedLengths[0..<hlit])
        guard literalLengths.count > 256, literalLengths[256] > 0 else {
            throw .invalidArchive("Dynamic DEFLATE block missing end-of-block symbol 256")
        }

        let distanceLengths = Array(combinedLengths[hlit..<(hlit + hdist)])
        let literalTable = try HuffmanTable.build(lengths: literalLengths, allowEmpty: false)
        let distanceTable = try HuffmanTable.build(lengths: distanceLengths, allowEmpty: true)
        return DynamicTables(literalTable: literalTable, distanceTable: distanceTable)
    }

    private static func decodeCodeLengths(
        reader: inout BitReader,
        codeLengthTable: HuffmanTable,
        totalCount: Int
    ) throws(OfficeError) -> [Int] {
        var lengths = [Int]()
        lengths.reserveCapacity(totalCount)

        while lengths.count < totalCount {
            let symbol = try reader.decodeSymbol(using: codeLengthTable)
            switch symbol {
            case 0...15:
                lengths.append(symbol)
            case 16:
                guard let previous = lengths.last else {
                    throw .invalidArchive("DEFLATE code length repeat symbol 16 at start of table")
                }
                let repeatCount = 3 + (try reader.readBits(2))
                guard lengths.count + repeatCount <= totalCount else {
                    throw .invalidArchive("DEFLATE code length repeat 16 overflows table")
                }
                for _ in 0..<repeatCount {
                    lengths.append(previous)
                }
            case 17:
                let repeatCount = 3 + (try reader.readBits(3))
                guard lengths.count + repeatCount <= totalCount else {
                    throw .invalidArchive("DEFLATE zero repeat 17 overflows table")
                }
                for _ in 0..<repeatCount {
                    lengths.append(0)
                }
            case 18:
                let repeatCount = 11 + (try reader.readBits(7))
                guard lengths.count + repeatCount <= totalCount else {
                    throw .invalidArchive("DEFLATE zero repeat 18 overflows table")
                }
                for _ in 0..<repeatCount {
                    lengths.append(0)
                }
            default:
                throw .invalidArchive("Invalid DEFLATE code length symbol \(symbol)")
            }
        }
        return lengths
    }

    private static func buildFixedLiteralTable() -> HuffmanTable {
        var lengths = [Int](repeating: 0, count: 288)
        for sym in 0...143 { lengths[sym] = 8 }
        for sym in 144...255 { lengths[sym] = 9 }
        for sym in 256...279 { lengths[sym] = 7 }
        for sym in 280...287 { lengths[sym] = 8 }
        return HuffmanTable.buildUnchecked(lengths: lengths)
    }

    private static func buildFixedDistanceTable() -> HuffmanTable {
        let lengths = [Int](repeating: 5, count: 32)
        return HuffmanTable.buildUnchecked(lengths: lengths)
    }

    // MARK: Deflate Compression (LZ77 + Fixed Huffman vs Stored)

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

    private static func encodeFixedHuffmanLZ77(_ buffer: UnsafeRawBufferPointer) -> Data {
        var writer = BitWriter(capacity: max(16, buffer.count / 2))
        writer.writeBits(1, count: 1) // BFINAL = 1
        writer.writeBits(1, count: 2) // BTYPE = 01 (Fixed Huffman)

        let total = buffer.count
        if total == 0 {
            writeFixedLiteralOrLength(256, to: &writer)
            writer.flushToByteBoundary()
            return Data(writer.bytes)
        }

        let windowSize = 32_768
        let hashBuckets = 4_096
        let maxChainLength = 32
        var head = [Int](repeating: -1, count: hashBuckets)
        var prev = [Int](repeating: -1, count: total)
        var pos = 0

        while pos < total {
            var bestLen = 0
            var bestDist = 0

            if pos + 2 < total {
                let hash = hashTriplet(buffer, at: pos)
                var candidate = head[hash]
                prev[pos] = candidate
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
                    candidate = prev[candidate]
                    chainSteps += 1
                }
            }

            if bestLen >= 3 {
                writeFixedMatch(length: bestLen, distance: bestDist, to: &writer)
                let nextPos = pos + bestLen
                var insertPos = pos + 1
                while insertPos < nextPos {
                    if insertPos + 2 < total {
                        let subHash = hashTriplet(buffer, at: insertPos)
                        prev[insertPos] = head[subHash]
                        head[subHash] = insertPos
                    }
                    insertPos += 1
                }
                pos = nextPos
            } else {
                writeFixedLiteralOrLength(Int(buffer[pos]), to: &writer)
                pos += 1
            }
        }

        writeFixedLiteralOrLength(256, to: &writer)
        writer.flushToByteBoundary()
        return Data(writer.bytes)
    }

    private static func hashTriplet(_ buffer: UnsafeRawBufferPointer, at pos: Int) -> Int {
        let byte0 = Int(buffer[pos])
        let byte1 = Int(buffer[pos + 1])
        let byte2 = Int(buffer[pos + 2])
        return ((byte0 << 10) ^ (byte1 << 5) ^ byte2) & 0x0FFF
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

// MARK: - Internal Supporting Types

private struct DynamicTables: Sendable {
    let literalTable: HuffmanTable
    let distanceTable: HuffmanTable
}

private struct HuffmanTable: Sendable {
    let maxBits: Int
    let mask: Int
    let entries: [UInt32]

    static func build(lengths: [Int], allowEmpty: Bool) throws(OfficeError) -> HuffmanTable {
        let maxAllowedBits = 15
        var blCount = [Int](repeating: 0, count: maxAllowedBits + 1)
        var actualMaxBits = 0
        var activeSymbols = 0

        for length in lengths where length > 0 {
            guard length <= maxAllowedBits else {
                throw .invalidArchive("Huffman code length \(length) exceeds 15")
            }
            blCount[length] += 1
            activeSymbols += 1
            if length > actualMaxBits {
                actualMaxBits = length
            }
        }

        if activeSymbols == 0 {
            if allowEmpty {
                return HuffmanTable(maxBits: 0, mask: 0, entries: [])
            }
            throw .invalidArchive("Empty Huffman code table")
        }

        var usedSpace = 0
        for bits in 1...maxAllowedBits {
            usedSpace += blCount[bits] << (maxAllowedBits - bits)
        }
        let fullSpace = 1 << maxAllowedBits
        if usedSpace > fullSpace {
            throw .invalidArchive("Oversubscribed Huffman code table")
        }
        if usedSpace < fullSpace && !(activeSymbols == 1 && blCount[1] == 1) {
            throw .invalidArchive("Incomplete Huffman code table")
        }

        return populateTable(lengths: lengths, blCount: blCount, actualMaxBits: actualMaxBits)
    }

    static func buildUnchecked(lengths: [Int]) -> HuffmanTable {
        var blCount = [Int](repeating: 0, count: 16)
        var actualMaxBits = 0
        for length in lengths where length > 0 {
            blCount[length] += 1
            if length > actualMaxBits {
                actualMaxBits = length
            }
        }
        return populateTable(lengths: lengths, blCount: blCount, actualMaxBits: actualMaxBits)
    }

    private static func populateTable(
        lengths: [Int],
        blCount: [Int],
        actualMaxBits: Int
    ) -> HuffmanTable {
        var nextCode = [Int](repeating: 0, count: 16)
        var code = 0
        for bits in 1...15 {
            code = (code + blCount[bits - 1]) << 1
            nextCode[bits] = code
        }

        let tableSize = 1 << actualMaxBits
        var entries = [UInt32](repeating: 0, count: tableSize)

        for (symbol, len) in lengths.enumerated() where len > 0 {
            let assigned = nextCode[len]
            nextCode[len] += 1
            let reversed = reverseBits(assigned, count: len)
            let packed = (UInt32(symbol) << 8) | UInt32(len)
            let step = 1 << len
            var slot = reversed
            while slot < tableSize {
                entries[slot] = packed
                slot += step
            }
        }

        return HuffmanTable(maxBits: actualMaxBits, mask: tableSize - 1, entries: entries)
    }
}

private func reverseBits(_ value: Int, count: Int) -> Int {
    var input = value
    var reversed = 0
    for _ in 0..<count {
        reversed = (reversed << 1) | (input & 1)
        input >>= 1
    }
    return reversed
}

private struct BitReader {
    let buffer: UnsafeRawBufferPointer
    var byteOffset: Int = 0
    var bitBuffer: UInt64 = 0
    var bitCount: Int = 0

    mutating func fillBits(_ needed: Int) {
        while bitCount < needed, byteOffset < buffer.count {
            bitBuffer |= UInt64(buffer[byteOffset]) << bitCount
            bitCount += 8
            byteOffset += 1
        }
    }

    mutating func readBits(_ count: Int) throws(OfficeError) -> Int {
        fillBits(count)
        guard bitCount >= count else {
            throw .invalidArchive("Unexpected end of DEFLATE stream")
        }
        let mask: UInt64 = count == 64 ? UInt64.max : ((1 << count) - 1)
        let result = Int(bitBuffer & mask)
        bitBuffer >>= count
        bitCount -= count
        return result
    }

    mutating func decodeSymbol(using table: HuffmanTable) throws(OfficeError) -> Int {
        guard table.maxBits > 0 else {
            throw .invalidArchive("Attempted to decode from empty distance Huffman tree")
        }
        fillBits(table.maxBits)
        let index = Int(bitBuffer) & table.mask
        let entry = table.entries[index]
        let codeLen = Int(entry & 0xFF)
        guard codeLen > 0, bitCount >= codeLen else {
            throw .invalidArchive("Invalid or truncated Huffman code in DEFLATE stream")
        }
        bitBuffer >>= codeLen
        bitCount -= codeLen
        return Int(entry >> 8)
    }

    mutating func alignToByte() {
        let discard = bitCount & 7
        if discard > 0 {
            bitBuffer >>= discard
            bitCount -= discard
        }
    }

    mutating func readUInt16LE() throws(OfficeError) -> UInt16 {
        let low = try readBits(8)
        let high = try readBits(8)
        return UInt16(low | (high << 8))
    }

    mutating func copyBytes(count: Int, into sink: inout OutputSink) throws(OfficeError) {
        guard count > 0 else { return }
        try sink.validateGrowth(additionalBytes: count)

        let bufferedBytes = bitCount / 8
        let totalAvailable = bufferedBytes + (buffer.count - byteOffset)
        guard totalAvailable >= count else {
            throw .invalidArchive("Truncated stored DEFLATE block")
        }

        var remaining = count
        while remaining > 0, bitCount >= 8 {
            sink.bytes.append(UInt8(bitBuffer & 0xFF))
            bitBuffer >>= 8
            bitCount -= 8
            remaining -= 1
        }

        if remaining > 0 {
            let slice = UnsafeRawBufferPointer(rebasing: buffer[byteOffset..<(byteOffset + remaining)])
            sink.bytes.append(contentsOf: slice)
            byteOffset += remaining
        }
    }
}

private struct OutputSink {
    private static let ratioGraceThreshold = 65_536

    let compressedSize: Int
    let maxUncompressedSize: Int
    let maxCompressionRatio: Int
    var bytes: [UInt8] = []

    mutating func validateGrowth(additionalBytes: Int) throws(OfficeError) {
        let proposedSize = bytes.count + additionalBytes
        if proposedSize > maxUncompressedSize {
            throw .securityLimitExceeded(
                "Decompressed output (\(proposedSize) bytes) exceeds limit of \(maxUncompressedSize) bytes"
            )
        }
        if proposedSize > Self.ratioGraceThreshold, maxCompressionRatio > 0 {
            let denom = Int64(max(1, compressedSize))
            if Int64(proposedSize) > denom * Int64(maxCompressionRatio) {
                throw .securityLimitExceeded(
                    "Decompression ratio exceeds maximum allowed ratio of \(maxCompressionRatio):1"
                )
            }
        }
    }

    mutating func appendLiteral(_ byte: UInt8) throws(OfficeError) {
        try validateGrowth(additionalBytes: 1)
        bytes.append(byte)
    }

    mutating func appendMatch(length: Int, distance: Int) throws(OfficeError) {
        guard distance > 0, distance <= bytes.count else {
            throw .invalidArchive("DEFLATE match distance \(distance) exceeds output buffer (\(bytes.count))")
        }

        var remaining = length
        var sourceIndex = bytes.count - distance
        while remaining > 0 {
            let step = min(remaining, 4_096)
            try validateGrowth(additionalBytes: step)
            for _ in 0..<step {
                let copied = bytes[sourceIndex]
                bytes.append(copied)
                sourceIndex += 1
            }
            remaining -= step
        }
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
        let reversed = reverseBits(code, count: length)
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
