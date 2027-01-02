import Foundation

// MARK: - RFC 1951 Inflater

/// Incremental raw-DEFLATE (RFC 1951) decoder that keeps only a 32 KB sliding window, the
/// not-yet-consumed input, and the output of the current ``read(maxCount:)`` call in memory.
///
/// Feed compressed bytes in chunks of any size with ``feed(_:)``, call ``endInput()`` after the last
/// chunk, and pull output with ``read(maxCount:)``. Each decoding step (block header, dynamic table
/// header, one literal/length + distance code) is atomic: when input runs out mid-step the bit
/// cursor is rewound and the step resumes after the next ``feed(_:)``.
///
/// The decoder enforces format validity only. Size, ratio, and CRC limits belong to the caller.
package final class PureDeflateStream {
    private enum Stage {
        case blockHeader
        case storedHeader
        case stored(remaining: Int)
        case dynamicHeader
        case symbols
        case copyMatch(length: Int, distance: Int)
        case finished
    }

    private enum StepError: Error {
        case needInput
        case corrupt(OfficeError)
    }

    private static let windowSize = 32_768
    private static let windowMask = windowSize - 1

    private var window = [UInt8](repeating: 0, count: PureDeflateStream.windowSize)
    private var windowPos = 0
    private var windowFilled = 0

    private var input: [UInt8] = []
    private var inputPos = 0
    private var bitBuffer: UInt64 = 0
    private var bitCount = 0
    private var inputEnded = false

    private var stage: Stage = .blockHeader
    private var isFinalBlock = false
    private var literalTable = PureDeflateCodec.fixedLiteralTable
    private var distanceTable = PureDeflateCodec.fixedDistanceTable

    package init() {}

    /// `true` once the final block's end-of-block code has been decoded.
    package var isFinished: Bool {
        if case .finished = stage { return true }
        return false
    }

    /// Whole bytes fed but not consumed; after ``isFinished`` these are trailing bytes.
    package var unconsumedByteCount: Int {
        (input.count - inputPos) + bitCount / 8
    }

    /// Appends compressed input. Bytes already consumed are discarded, so memory stays bounded.
    package func feed(_ bytes: Data) {
        if inputPos > 0 {
            input.removeFirst(inputPos)
            inputPos = 0
        }
        input.append(contentsOf: bytes)
    }

    /// Declares that no more input will be fed; a later underflow is reported as truncation.
    package func endInput() {
        inputEnded = true
    }

    /// Decodes up to `maxCount` bytes. Returns fewer (possibly zero) bytes when more input is needed
    /// or the stream is finished.
    package func read(maxCount: Int) throws(OfficeError) -> Data {
        var out: [UInt8] = []
        out.reserveCapacity(max(0, maxCount))
        while out.count < maxCount, !isFinished {
            let checkpoint = (inputPos, bitBuffer, bitCount)
            do throws(StepError) {
                try step(into: &out, limit: maxCount)
            } catch {
                switch error {
                case .corrupt(let officeError):
                    throw officeError
                case .needInput:
                    (inputPos, bitBuffer, bitCount) = checkpoint
                    if inputEnded {
                        throw .damaged("Unexpected end of DEFLATE stream")
                    }
                    return Data(out)
                }
            }
        }
        return Data(out)
    }

    // MARK: State Machine

    private func step(into out: inout [UInt8], limit: Int) throws(StepError) {
        switch stage {
        case .blockHeader:
            let header = try readBits(3)
            isFinalBlock = (header & 1) == 1
            switch header >> 1 {
            case 0:
                stage = .storedHeader
            case 1:
                literalTable = PureDeflateCodec.fixedLiteralTable
                distanceTable = PureDeflateCodec.fixedDistanceTable
                stage = .symbols
            case 2:
                stage = .dynamicHeader
            default:
                throw .corrupt(.damaged("Invalid DEFLATE block type 11"))
            }

        case .storedHeader:
            bitBuffer >>= UInt64(bitCount & 7)
            bitCount -= bitCount & 7
            let header = try readBits(32)
            let length = header & 0xFFFF
            guard length == (~(header >> 16) & 0xFFFF) else {
                throw .corrupt(.damaged("Stored DEFLATE block LEN/NLEN mismatch"))
            }
            stage = length == 0 ? endOfBlockStage() : .stored(remaining: length)

        case .stored(let remaining):
            let copied = try copyStoredBytes(count: min(remaining, limit - out.count), into: &out)
            stage = copied == remaining ? endOfBlockStage() : .stored(remaining: remaining - copied)

        case .dynamicHeader:
            let tables = try readDynamicTables()
            literalTable = tables.literal
            distanceTable = tables.distance
            stage = .symbols

        case .symbols:
            try decodeSymbol(into: &out)

        case let .copyMatch(length, distance):
            let count = min(length, limit - out.count)
            for _ in 0..<count {
                emit(window[(windowPos - distance) & Self.windowMask], into: &out)
            }
            stage = count == length ? .symbols : .copyMatch(length: length - count, distance: distance)

        case .finished:
            return
        }
    }

    private func endOfBlockStage() -> Stage {
        isFinalBlock ? .finished : .blockHeader
    }

    private func decodeSymbol(into out: inout [UInt8]) throws(StepError) {
        let symbol = try readSymbol(literalTable)
        if symbol < 256 {
            emit(UInt8(symbol), into: &out)
            return
        }
        if symbol == 256 {
            stage = endOfBlockStage()
            return
        }
        guard symbol <= 285 else {
            throw .corrupt(.damaged("Invalid DEFLATE literal/length symbol \(symbol)"))
        }
        let lengthIndex = symbol - 257
        let lengthExtra = PureDeflateCodec.lengthExtraBits[lengthIndex]
        let length = PureDeflateCodec.lengthBases[lengthIndex] + (lengthExtra > 0 ? try readBits(lengthExtra) : 0)

        let distSymbol = try readSymbol(distanceTable)
        guard distSymbol < 30 else {
            throw .corrupt(.damaged("Invalid DEFLATE distance symbol \(distSymbol)"))
        }
        let distExtra = PureDeflateCodec.distanceExtraBits[distSymbol]
        let distance = PureDeflateCodec.distanceBases[distSymbol] + (distExtra > 0 ? try readBits(distExtra) : 0)
        guard distance <= windowFilled else {
            throw .corrupt(.damaged("DEFLATE match distance \(distance) exceeds output buffer (\(windowFilled))"))
        }
        stage = .copyMatch(length: length, distance: distance)
    }

    private func readDynamicTables() throws(StepError) -> (literal: HuffmanTable, distance: HuffmanTable) {
        let hlit = try readBits(5) + 257
        let hdist = try readBits(5) + 1
        let hclen = try readBits(4) + 4
        guard hlit <= 286, hdist <= 30 else {
            throw .corrupt(.damaged("Dynamic DEFLATE HLIT/HDIST count out of range"))
        }

        var codeLengthLengths = [Int](repeating: 0, count: 19)
        for idx in 0..<hclen {
            codeLengthLengths[PureDeflateCodec.codeLengthOrder[idx]] = try readBits(3)
        }
        let codeLengthTable = try buildTable(codeLengthLengths, allowEmpty: false)

        let total = hlit + hdist
        var lengths: [Int] = []
        lengths.reserveCapacity(total)
        while lengths.count < total {
            let symbol = try readSymbol(codeLengthTable)
            let repeated: Int
            let value: Int
            switch symbol {
            case 0...15:
                lengths.append(symbol)
                continue
            case 16:
                guard let previous = lengths.last else {
                    throw .corrupt(.damaged("DEFLATE code length repeat symbol 16 at start of table"))
                }
                repeated = 3 + (try readBits(2))
                value = previous
            case 17:
                repeated = 3 + (try readBits(3))
                value = 0
            case 18:
                repeated = 11 + (try readBits(7))
                value = 0
            default:
                throw .corrupt(.damaged("Invalid DEFLATE code length symbol \(symbol)"))
            }
            guard lengths.count + repeated <= total else {
                throw .corrupt(.damaged("DEFLATE code length repeat \(symbol) overflows table"))
            }
            lengths.append(contentsOf: repeatElement(value, count: repeated))
        }

        guard lengths[256] > 0 else {
            throw .corrupt(.damaged("Dynamic DEFLATE block missing end-of-block symbol 256"))
        }
        let literal = try buildTable(Array(lengths[0..<hlit]), allowEmpty: false)
        let distance = try buildTable(Array(lengths[hlit...]), allowEmpty: true)
        return (literal, distance)
    }

    private func buildTable(_ lengths: [Int], allowEmpty: Bool) throws(StepError) -> HuffmanTable {
        do {
            return try HuffmanTable.build(lengths: lengths, allowEmpty: allowEmpty)
        } catch {
            throw .corrupt(error)
        }
    }

    // MARK: Bit Input and Window Output

    private func fillBits(_ needed: Int) {
        while bitCount < needed, inputPos < input.count {
            bitBuffer |= UInt64(input[inputPos]) << UInt64(bitCount)
            bitCount += 8
            inputPos += 1
        }
    }

    private func readBits(_ count: Int) throws(StepError) -> Int {
        fillBits(count)
        guard bitCount >= count else { throw .needInput }
        let value = Int(truncatingIfNeeded: bitBuffer & ((1 << UInt64(count)) - 1))
        bitBuffer >>= UInt64(count)
        bitCount -= count
        return value
    }

    private func readSymbol(_ table: HuffmanTable) throws(StepError) -> Int {
        guard table.maxBits > 0 else {
            throw .corrupt(.damaged("Attempted to decode from empty distance Huffman tree"))
        }
        fillBits(table.maxBits)
        // Missing high bits read as zero; the table replicates each code across them, so a code no longer
        // than `bitCount` is already decoded correctly.
        let entry = table.entries[Int(truncatingIfNeeded: bitBuffer) & table.mask]
        let codeLength = Int(entry & 0xFF)
        if codeLength == 0 || codeLength > bitCount {
            if bitCount < table.maxBits { throw .needInput }
            throw .corrupt(.damaged("Invalid or truncated Huffman code in DEFLATE stream"))
        }
        bitBuffer >>= UInt64(codeLength)
        bitCount -= codeLength
        return Int(entry >> 8)
    }

    /// Copies up to `count` stored-block bytes (already byte-aligned); returns how many were available.
    private func copyStoredBytes(count: Int, into out: inout [UInt8]) throws(StepError) -> Int {
        var copied = 0
        while copied < count, bitCount >= 8 {
            emit(UInt8(truncatingIfNeeded: bitBuffer), into: &out)
            bitBuffer >>= 8
            bitCount -= 8
            copied += 1
        }
        let direct = min(count - copied, input.count - inputPos)
        for idx in inputPos..<(inputPos + direct) {
            emit(input[idx], into: &out)
        }
        inputPos += direct
        copied += direct
        if copied == 0 && count > 0 { throw .needInput }
        return copied
    }

    @inline(__always)
    private func emit(_ byte: UInt8, into out: inout [UInt8]) {
        out.append(byte)
        window[windowPos] = byte
        windowPos = (windowPos + 1) & Self.windowMask
        if windowFilled < Self.windowSize {
            windowFilled += 1
        }
    }
}
