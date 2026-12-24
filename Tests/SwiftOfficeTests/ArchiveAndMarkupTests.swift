import Foundation
import Testing
@testable import SwiftOffice
@testable import SwiftOfficeCore
@testable import SwiftXLSX

// MARK: - Fixtures

private enum W2Fixtures {
    /// Deterministic pseudo-random bytes (64-bit LCG), poorly compressible.
    static func noise(count: Int, seed: UInt64 = 0x9E37_79B9_7F4A_7C15) -> Data {
        var state = seed
        var out = Data(count: count)
        for idx in 0..<count {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            out[idx] = UInt8(truncatingIfNeeded: state >> 33)
        }
        return out
    }

    /// Compressible text with a varied alphabet so zlib emits dynamic-Huffman blocks.
    static func prose(count: Int) -> Data {
        let words = ["alpha", "beta", "gamma", "delta", "sheet", "cell", "row", "value", "Σ", "日本語", "\n", "  "]
        var state: UInt64 = 42
        var text = ""
        while text.utf8.count < count {
            state = state &* 6_364_136_223_846_793_005 &+ 1
            text += words[Int(state >> 59) % words.count] + " "
        }
        return Data(text.utf8.prefix(count))
    }

    /// Raw-DEFLATE stored blocks (BTYPE=00), split at `blockSize`.
    static func storedDeflate(_ payload: Data, blockSize: Int = 40_000) -> Data {
        var out = Data()
        var offset = 0
        repeat {
            let end = min(offset + blockSize, payload.count)
            let len = UInt16(end - offset)
            out.append(end == payload.count ? 0x01 : 0x00)
            out.append(contentsOf: [UInt8(len & 0xFF), UInt8(len >> 8), UInt8(~len & 0xFF), UInt8(~len >> 8)])
            out.append(payload.subdata(in: offset..<end))
            offset = end
        } while offset < payload.count
        return out
    }

    static func blockType(_ deflate: Data) -> UInt8 {
        (deflate[deflate.startIndex] >> 1) & 0b11
    }

    /// Feeds `compressed` in `feedSize` slices and drains up to `readSize` bytes per call.
    static func inflateIncrementally(_ compressed: Data, feedSize: Int, readSize: Int) throws -> Data {
        let stream = PureDeflateStream()
        var out = Data()
        var offset = 0
        while !stream.isFinished {
            let chunk = try stream.read(maxCount: readSize)
            #expect(chunk.count <= readSize)
            out.append(chunk)
            guard chunk.isEmpty, !stream.isFinished else { continue }
            if offset >= compressed.count {
                stream.endInput()
                continue
            }
            let end = min(offset + feedSize, compressed.count)
            stream.feed(compressed.subdata(in: offset..<end))
            offset = end
        }
        return out
    }

    static func xlsxPackage(sheetZIPName: String, sheetTarget: String, sheetXML: String) -> ZIPArchive {
        let contentTypes = """
        <?xml version="1.0" encoding="UTF-8"?>
        <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
        <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
        <Default Extension="xml" ContentType="application/xml"/>
        <Override PartName="/xl/workbook.xml" \
        ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/>
        <Override PartName="/\(sheetZIPName)" \
        ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/>
        </Types>
        """
        let rootRels = """
        <?xml version="1.0" encoding="UTF-8"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
        <Relationship Id="rId1" \
        Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" \
        Target="xl/workbook.xml"/>
        </Relationships>
        """
        let workbook = """
        <?xml version="1.0" encoding="UTF-8"?>
        <workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" \
        xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">
        <sheets><sheet name="Data" sheetId="1" r:id="rId1"/></sheets></workbook>
        """
        let workbookRels = """
        <?xml version="1.0" encoding="UTF-8"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
        <Relationship Id="rId1" \
        Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" \
        Target="\(sheetTarget)"/>
        </Relationships>
        """
        return ZIPArchive(entries: [
            ZIPEntry(path: "[Content_Types].xml", data: Data(contentTypes.utf8)),
            ZIPEntry(path: "_rels/.rels", data: Data(rootRels.utf8)),
            ZIPEntry(path: "xl/workbook.xml", data: Data(workbook.utf8)),
            ZIPEntry(path: "xl/_rels/workbook.xml.rels", data: Data(workbookRels.utf8)),
            ZIPEntry(path: sheetZIPName, data: Data(sheetXML.utf8))
        ])
    }

    /// Local-header payload offset: 30-byte header + name + extra field.
    static func payloadOffset(in archive: Data, meta: StreamingZIPEntryMeta) -> UInt64 {
        let base = archive.startIndex + Int(meta.localHeaderOffset)
        let nameLen = Int(archive[base + 26]) | (Int(archive[base + 27]) << 8)
        let extraLen = Int(archive[base + 28]) | (Int(archive[base + 29]) << 8)
        return meta.localHeaderOffset + UInt64(30 + nameLen + extraLen)
    }
}

// MARK: - PureDeflateStream

@Suite("PureDeflateStream incremental RFC 1951 decoder")
struct PureDeflateStreamTests {
    private static let feedSizes = [1, 17, 65_536]

    @Test("Stored, fixed-Huffman, and dynamic-Huffman payloads decode identically for 1/17/64K feeds")
    func decodesAllBlockTypesAcrossChunkings() throws {
        let storedPayload = W2Fixtures.noise(count: 100_000)
        let stored = W2Fixtures.storedDeflate(storedPayload)
        #expect(W2Fixtures.blockType(stored) == 0)

        let fixedPayload = Data("abcabcabcabd hello hello hello world".utf8)
        let fixed = PureDeflateCodec.deflate(fixedPayload)
        #expect(W2Fixtures.blockType(fixed) == 1)

        // Repeats 20 KB apart (inside the 32 KB window) and a long multi-block zlib stream.
        let chunk = W2Fixtures.noise(count: 20_000, seed: 7)
        let dynamicPayload = W2Fixtures.prose(count: 300_000) + chunk + W2Fixtures.prose(count: 5_000) + chunk
        let dynamic = try Compression.deflate(dynamicPayload)
        #expect(W2Fixtures.blockType(dynamic) == 2)

        for (compressed, expected) in [(stored, storedPayload), (fixed, fixedPayload), (dynamic, dynamicPayload)] {
            for feed in Self.feedSizes {
                for readSize in [1_000, 65_536] where feed > 1 || readSize == 65_536 {
                    let decoded = try W2Fixtures.inflateIncrementally(compressed, feedSize: feed, readSize: readSize)
                    #expect(decoded == expected, "feed \(feed), read \(readSize)")
                }
            }
            #expect(try PureDeflateCodec.inflate(compressed) == expected)
        }
    }

    @Test("32 KB window: near-maximum-distance matches (zlib caps at 32 KB minus lookahead) resolve across ring wraps")
    func maximumDistanceMatches() throws {
        let block = W2Fixtures.noise(count: 32_000, seed: 99)
        let payload = block + block + block
        let compressed = try Compression.deflate(payload, level: 9)
        #expect(compressed.count < payload.count / 2, "zlib must have emitted 32_000-distance matches")
        #expect(try W2Fixtures.inflateIncrementally(compressed, feedSize: 4_096, readSize: 777) == payload)
    }

    @Test("Folders marked only by an attribute are not parts, and empty compressed parts stay readable")
    func folderAttributesAndEmptyParts() throws {
        let empty = CompressedEntrySlice(
            rawCompressed: Data(), method: ZIPArchive.methodDeflate, crc32: 0, uncompressedSize: 0, maxCompressionRatio: 0
        )
        let source = try ZIPArchive(data: Workbook(sheets: [Worksheet(name: "S", rows: [["x"]])]).data())
        var bytes = try ZIPArchive(entries: source.entries + [
            ZIPEntry(path: "xl", data: Data(), compress: false),
            ZIPEntry(path: "xl/media/empty.bin", payload: .compressed(empty))
        ]).serialize()
        // The central directory record named "xl": the name length is at 28, the name at 46.
        let signature = Data([0x50, 0x4B, 1, 2])
        var search = bytes.startIndex..<bytes.endIndex
        var found: Int?
        while found == nil, let match = bytes.range(of: signature, in: search) {
            let start = match.lowerBound
            let name = bytes[(start + 46)..<(start + 48)]
            if bytes[start + 28] == 2, name == Data("xl".utf8) { found = start }
            search = match.upperBound..<bytes.endIndex
        }
        let record = try #require(found)
        bytes[record + 38] = 0x10

        let package = try OPCPackage(data: bytes)
        #expect(!package.partPaths.contains("/xl"))
        #expect(package.partPaths.contains("/xl/workbook.xml"))
        #expect(try StreamingZIPArchive(data: bytes).entriesByCanonicalKey["/xl"] == nil)

        let saved = try ZIPArchive(data: package.serialize())
        #expect(!saved.entries.contains { $0.path == "xl" })
        let part = try #require(saved.entries.first { $0.path == "xl/media/empty.bin" })
        guard case .compressed(let slice) = part.payload else { Issue.record("expected a stored slice"); return }
        #expect(slice.method == ZIPArchive.methodStored)
    }

    @Test("Truncation, bad block type, LEN/NLEN mismatch, and far distances are rejected; trailing bytes counted")
    func rejectsCorruptStreams() throws {
        let payload = W2Fixtures.prose(count: 50_000)
        let compressed = try Compression.deflate(payload)

        let truncated = PureDeflateStream()
        truncated.feed(compressed.prefix(compressed.count / 2))
        truncated.endInput()
        #expect(throws: OfficeError.self) {
            while !truncated.isFinished { _ = try truncated.read(maxCount: 65_536) }
        }

        let badType = PureDeflateStream()
        badType.feed(Data([0x07]))
        #expect(throws: OfficeError.self) { _ = try badType.read(maxCount: 16) }

        let badStored = PureDeflateStream()
        badStored.feed(Data([0x01, 0x05, 0x00, 0x00, 0x00]))
        #expect(throws: OfficeError.self) { _ = try badStored.read(maxCount: 16) }

        // Fixed block: literal 'a' (code 0x91), length-3 match (symbol 257), distance code 0 or 1, end of block.
        let nearMatch = PureDeflateStream()
        nearMatch.feed(Data([0x4B, 0x04, 0x02, 0x00]))
        #expect(try nearMatch.read(maxCount: 16) == Data("aaaa".utf8))
        // Distance 2 with only one byte of history must be rejected.
        let farMatch = PureDeflateStream()
        farMatch.feed(Data([0x4B, 0x04, 0x42, 0x00]))
        #expect(throws: OfficeError.self) {
            while !farMatch.isFinished { _ = try farMatch.read(maxCount: 16) }
        }

        let trailing = PureDeflateStream()
        trailing.feed(PureDeflateCodec.deflate(Data("tail".utf8)) + Data([0xAA, 0xBB]))
        #expect(try trailing.read(maxCount: 64) == Data("tail".utf8))
        #expect(trailing.isFinished)
        #expect(trailing.unconsumedByteCount == 2)
    }

    @Test("StreamingZIPEntryStream pure-Swift path pulls bounded compressed slices and yields bounded chunks")
    func streamingEntryUsesBoundedMemory() throws {
        let payload = W2Fixtures.prose(count: 1_500_000)
        let archive = try ZIPArchive(entries: [ZIPEntry(path: "xl/worksheets/sheet1.xml", data: payload)]).serialize()
        let zip = try StreamingZIPArchive(data: archive)
        let meta = try #require(zip.entryMeta("xl/worksheets/sheet1.xml"))
        #expect(meta.method == ZIPArchive.methodDeflate)

        let chunkSize = 65_536
        var largestRead = 0
        let stream = try StreamingZIPEntryStream(
            meta: meta,
            payloadStartOffset: W2Fixtures.payloadOffset(in: archive, meta: meta),
            readCompressedSlice: { offset, count throws(OfficeError) in
                largestRead = max(largestRead, count)
                return archive.subdata(in: Int(offset)..<(Int(offset) + count))
            },
            chunkSize: chunkSize,
            limits: .standard,
            usePureSwiftInflater: true
        )
        var out = Data()
        var chunks = 0
        while let next = try stream.nextChunk() {
            #expect(next.count <= chunkSize)
            out.append(next)
            chunks += 1
        }
        #expect(out == payload)
        #expect(chunks >= payload.count / chunkSize)
        #expect(largestRead <= chunkSize)
    }
}

// MARK: - ZIP / OPC conformance

@Suite("ZIP and OPC reader/writer conformance")
struct ArchiveConformanceTests {
    @Test("Streaming lookup finds percent-encoded ZIP names by decoded OPC part name, literal % stays exact")
    func streamingPercentDecodedLookup() throws {
        let archive = try ZIPArchive(entries: [
            ZIPEntry(path: "xl/worksheets/sheet%201.xml", data: Data("one".utf8)),
            ZIPEntry(path: "media/100%25.png", data: Data("pct".utf8)),
            ZIPEntry(path: "media/50%.png", data: Data("literal".utf8))
        ]).serialize()
        let zip = try StreamingZIPArchive(data: archive)

        #expect(try zip.readAllData(path: "/xl/worksheets/sheet 1.xml") == Data("one".utf8))
        #expect(try zip.readAllData(path: "xl/worksheets/sheet%201.xml") == Data("one".utf8))
        #expect(zip.entryMeta("xl/worksheets/sheet 1.xml")?.path == "xl/worksheets/sheet%201.xml")
        #expect(try zip.readAllData(path: "media/100%.png") == Data("pct".utf8))
        #expect(try zip.readAllData(path: "media/50%.png") == Data("literal".utf8))
        // The query is never decoded: "%25" must not be decoded twice into "%".
        #expect(zip.entryMeta("media/100%2525.png") == nil)

        let colliding = try ZIPArchive(entries: [
            ZIPEntry(path: "a b.xml", data: Data("x".utf8)),
            ZIPEntry(path: "a%20b.xml", data: Data("y".utf8))
        ]).serialize()
        #expect(throws: OfficeError.self) { _ = try StreamingZIPArchive(data: colliding) }

        // Distinct OPC parts: `a%20b.xml` -> `/a b.xml` and `a%2520b.xml` -> `/a%20b.xml` must not collide.
        let distinctEscaped = try ZIPArchive(entries: [
            ZIPEntry(path: "a%20b.xml", data: Data("space".utf8)),
            ZIPEntry(path: "a%2520b.xml", data: Data("pct20".utf8))
        ]).serialize()
        let distinctZip = try StreamingZIPArchive(data: distinctEscaped)
        #expect(try distinctZip.readAllData(path: "/a b.xml") == Data("space".utf8))
        #expect(try distinctZip.readAllData(path: "/a%20b.xml") == Data("pct20".utf8))
    }

    @Test("Exact 32,768-distance ring wrap, chunk-boundary CRC verification, and trailing-byte rejection")
    func deflateMaxDistanceAndChunkBoundaryCRCVerification() throws {
        // Exact 32,768-byte distance match across multiple 32 KB ring wraps.
        let unit = W2Fixtures.noise(count: 32_768, seed: 4242)
        var rawDeflate: [UInt8] = [0x00, 0x00, 0x80, 0xFF, 0x7F] + Array(unit)
        // Final fixed-Huffman block: distance-32768 (code 29 = 5 bits 11101 -> reversed 10111, extra 13 bits = 0x1FFF)
        // with length 258 (symbol 285 -> 8 bits 11000101 -> reversed 10100011), followed by EOB (256 -> 7 bits 0000000).
        var bitAcc: UInt64 = 0
        var bitLen = 0
        func pushBits(_ val: Int, _ count: Int) {
            bitAcc |= UInt64(val) << UInt64(bitLen)
            bitLen += count
            while bitLen >= 8 {
                rawDeflate.append(UInt8(truncatingIfNeeded: bitAcc & 0xFF))
                bitAcc >>= 8
                bitLen -= 8
            }
        }
        func pushMSB(_ code: Int, _ count: Int) {
            var rev = 0
            for idx in 0..<count where (code & (1 << (count - 1 - idx))) != 0 { rev |= (1 << idx) }
            pushBits(rev, count)
        }
        pushBits(0b011, 3) // BFINAL=1, BTYPE=01 (fixed Huffman)
        pushMSB(0xC5, 8)   // symbol 285 -> length 258
        pushMSB(29, 5)     // distance symbol 29 -> base 24577 + 13 extra bits
        pushBits(8191, 13) // 24577 + 8191 = 32,768
        pushMSB(0, 7)      // EOB (256)
        if bitLen > 0 { rawDeflate.append(UInt8(truncatingIfNeeded: bitAcc & 0xFF)) }

        let decodedMaxDist = try W2Fixtures.inflateIncrementally(Data(rawDeflate), feedSize: 513, readSize: 1_024)
        #expect(decodedMaxDist == unit + unit.prefix(258))

        // Exact 64 KiB boundary entry with corrupted CRC-32 must fail on the FIRST `nextChunk()` call.
        let exact64K = W2Fixtures.prose(count: 65_536)
        let validArchive = try ZIPArchive(entries: [ZIPEntry(path: "exact.bin", data: exact64K)]).serialize()
        let validZip = try StreamingZIPArchive(data: validArchive)
        var badMeta = try #require(validZip.entryMeta("exact.bin"))
        let payloadOffset = W2Fixtures.payloadOffset(in: validArchive, meta: badMeta)
        badMeta = StreamingZIPEntryMeta(
            path: badMeta.path,
            normalizedPath: badMeta.normalizedPath,
            flags: badMeta.flags,
            method: badMeta.method,
            crc32: badMeta.crc32 ^ 0xDEAD_BEEF,
            compressedSize: badMeta.compressedSize,
            uncompressedSize: badMeta.uncompressedSize,
            localHeaderOffset: badMeta.localHeaderOffset,
            maxEndOffset: badMeta.maxEndOffset
        )
        for usePure in [true, false] {
            let badStream = try StreamingZIPEntryStream(
                meta: badMeta,
                payloadStartOffset: payloadOffset,
                readCompressedSlice: { off, cnt throws(OfficeError) in
                    validArchive.subdata(in: Int(off)..<(Int(off) + cnt))
                },
                chunkSize: 65_536,
                limits: .standard,
                usePureSwiftInflater: usePure
            )
            #expect(throws: OfficeError.self) { _ = try badStream.nextChunk() }
        }

        // Trailing unconsumed compressed bytes inside declared `compressedSize` must be rejected.
        let baseMeta = try #require(validZip.entryMeta("exact.bin"))
        let compRange = Int(payloadOffset)..<(Int(payloadOffset) + Int(baseMeta.compressedSize))
        let paddedArchive = validArchive.subdata(in: compRange) + Data([0xAA, 0xBB])
        let trailingMeta = StreamingZIPEntryMeta(
            path: baseMeta.path,
            normalizedPath: baseMeta.normalizedPath,
            flags: baseMeta.flags,
            method: baseMeta.method,
            crc32: baseMeta.crc32,
            compressedSize: baseMeta.compressedSize + 2,
            uncompressedSize: baseMeta.uncompressedSize,
            localHeaderOffset: 0,
            maxEndOffset: UInt64(paddedArchive.count)
        )
        for usePure in [true, false] {
            let trailingStream = try StreamingZIPEntryStream(
                meta: trailingMeta,
                payloadStartOffset: 0,
                readCompressedSlice: { off, cnt throws(OfficeError) in
                    paddedArchive.subdata(in: Int(off)..<(Int(off) + cnt))
                },
                chunkSize: 65_536,
                limits: .standard,
                usePureSwiftInflater: usePure
            )
            #expect(throws: OfficeError.self) { _ = try trailingStream.nextChunk() }
        }
    }

    @Test("StreamingXLSXReader and the DOM reader agree on a worksheet stored as sheet%201.xml")
    func streamingAndDOMReadersAgreeOnEncodedSheetName() throws {
        let sheet = """
        <?xml version="1.0" encoding="UTF-8"?>
        <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><sheetData>\
        <row r="1"><c r="A1"><v>42</v></c></row></sheetData></worksheet>
        """
        let data = try W2Fixtures.xlsxPackage(
            sheetZIPName: "xl/worksheets/sheet%201.xml",
            sheetTarget: "worksheets/sheet%201.xml",
            sheetXML: sheet
        ).serialize()

        guard case .spreadsheet(let book) = try OfficeDocument(data: data) else {
            Issue.record("expected a spreadsheet")
            return
        }
        let address = try CellAddress("A1")
        #expect(book.sheets.first?.cells[address]?.value == .number(42))

        let reader = try StreamingXLSXReader(data: data)
        let row = try #require(try reader.rows(ofSheetAt: 0).nextRow())
        #expect(row.value(atColumn: 1) == .number(42))
    }

    @Test("Compression-method flips are re-encoded with CRC checks; unchanged entries keep raw bytes")
    func writerHonorsCompressionMethodChanges() throws {
        let text = W2Fixtures.prose(count: 20_000)
        let original = try ZIPArchive(entries: [
            ZIPEntry(path: "deflated.xml", data: text, compress: true),
            ZIPEntry(path: "stored.bin", data: text, compress: false)
        ]).serialize()

        var reread = try ZIPArchive(data: original)
        #expect(try reread.serialize() == original, "untouched entries must reuse their compressed bytes")

        reread.entries[0].compress = false
        reread.entries[1].compress = true
        let flipped = try ZIPArchive(data: try reread.serialize())
        for entry in flipped.entries {
            guard case .compressed(let slice) = entry.payload else {
                Issue.record("expected a compressed payload")
                continue
            }
            let expectedMethod = entry.path == "deflated.xml" ? ZIPArchive.methodStored : ZIPArchive.methodDeflate
            #expect(slice.method == expectedMethod, "\(entry.path)")
            #expect(try entry.decodedData() == text)
        }
    }

    @Test("Aggregate ratio is order-independent and agrees between DOM and streaming readers")
    func aggregateRatioIsOrderIndependent() throws {
        // Packed here, because the writer itself keeps repetitive parts within the ratio.
        let zeros = Data(count: 60_000)
        let slice = CompressedEntrySlice(
            rawCompressed: try Compression.deflate(zeros), method: ZIPArchive.methodDeflate, crc32: CRC32.checksum(zeros),
            uncompressedSize: zeros.count, maxCompressionRatio: 0
        )
        let tiny = (0..<5).map { ZIPEntry(path: "zeros\($0).bin", payload: .compressed(slice)) }
        let bulk = ZIPEntry(path: "bulk.bin", data: W2Fixtures.noise(count: 2_000_000))
        for entries in [tiny + [bulk], [bulk] + tiny] {
            let data = try ZIPArchive(entries: entries).serialize()
            #expect(try ZIPArchive(data: data).entries.count == 6)
            #expect(try StreamingZIPArchive(data: data).entryPaths.count == 6)
        }

        let bomb = try ZIPArchive(entries: (0..<10).map { ZIPEntry(path: "z\($0).bin", payload: .compressed(slice)) })
            .serialize()
        #expect(throws: OfficeError.self) { _ = try ZIPArchive(data: bomb) }
        #expect(throws: OfficeError.self) { _ = try StreamingZIPArchive(data: bomb) }
    }

    @Test("In-flight ratio uses the declared compressed size, so chunk boundaries cannot fail valid entries")
    func inflightRatioIgnoresChunkBoundaries() throws {
        let payload = Data(count: 1_000_000) + W2Fixtures.noise(count: 1_000_000)
        let limits = SecurityLimits(maxCompressionRatio: 10)
        let data = try ZIPArchive(entries: [ZIPEntry(path: "mixed.bin", data: payload)]).serialize()

        #expect(try ZIPArchive(data: data, limits: limits).entries[0].decodedData(limits: limits) == payload)
        let zip = try StreamingZIPArchive(data: data, limits: limits)
        #expect(try zip.readAllData(path: "mixed.bin") == payload)
        let meta = try #require(zip.entryMeta("mixed.bin"))
        let pure = try StreamingZIPEntryStream(
            meta: meta,
            payloadStartOffset: W2Fixtures.payloadOffset(in: data, meta: meta),
            readCompressedSlice: { offset, count throws(OfficeError) in
                data.subdata(in: Int(offset)..<(Int(offset) + count))
            },
            chunkSize: 4_096,
            limits: limits,
            usePureSwiftInflater: true
        )
        var decoded = Data()
        while let chunk = try pure.nextChunk() { decoded.append(chunk) }
        #expect(decoded == payload)
    }

    @Test("L5: data masks decode failures as empty while decodedData(limits:) throws")
    func dataVersusDecodedData() throws {
        var bytes = try ZIPArchive(entries: [ZIPEntry(path: "a.txt", data: Data("hello".utf8), compress: false)])
            .serialize()
        let payloadIndex = try #require(bytes.firstRange(of: Data("hello".utf8))).lowerBound
        bytes[payloadIndex] = UInt8(ascii: "j")
        let entry = try ZIPArchive(data: bytes).entries[0]
        #expect(entry.data.isEmpty)
        #expect(throws: OfficeError.self) { _ = try entry.decodedData() }

        let empty = try ZIPArchive(data: try ZIPArchive(entries: [ZIPEntry(path: "e.txt", data: Data())]).serialize())
        #expect(try empty.entries[0].decodedData().isEmpty)
    }
}

// MARK: - Markup Compatibility, CFB, XMLWriter

@Suite("XML, Markup Compatibility, and CFB contracts")
struct MarkupAndCompoundFileTests {
    private static let mcURI = "http://schemas.openxmlformats.org/markup-compatibility/2006"

    private func unwrapNames(_ xml: String) throws -> [String] {
        let root = try XMLTreeParser.parse(xml).root
        return root.elementChildren.flatMap { MarkupCompatibility.unwrap($0) }.map(\.name)
    }

    @Test("Requires prefixes and the branch's own mc prefix resolve against declarations on Choice/Fallback")
    func branchScopedNamespaces() throws {
        let requiresOnChoice = """
        <root xmlns:mc="\(Self.mcURI)"><mc:AlternateContent>\
        <mc:Choice xmlns:wx="http://schemas.microsoft.com/office/word/2010/wordml" Requires="wx"><picked/></mc:Choice>\
        <mc:Fallback><fallback/></mc:Fallback></mc:AlternateContent></root>
        """
        #expect(try unwrapNames(requiresOnChoice) == ["picked"])

        let choicePrefixOnChoice = """
        <root xmlns:mc="\(Self.mcURI)"><mc:AlternateContent>\
        <alt:Choice xmlns:alt="\(Self.mcURI)" Requires="a14"><picked/></alt:Choice>\
        <mc:Fallback><fallback/></mc:Fallback></mc:AlternateContent></root>
        """
        #expect(try unwrapNames(choicePrefixOnChoice) == ["picked"])

        let fallbackDefaultNamespace = """
        <root xmlns:mc="\(Self.mcURI)"><mc:AlternateContent>\
        <mc:Choice Requires="unknownPrefix"><picked/></mc:Choice>\
        <Fallback xmlns="\(Self.mcURI)"><fallback/></Fallback></mc:AlternateContent></root>
        """
        #expect(try unwrapNames(fallbackDefaultNamespace) == ["fallback"])

        let unsupported = """
        <root xmlns:mc="\(Self.mcURI)"><mc:AlternateContent>\
        <mc:Choice xmlns:zz="urn:unsupported" Requires="zz"><picked/></mc:Choice>\
        <mc:Fallback><fallback/></mc:Fallback></mc:AlternateContent></root>
        """
        #expect(try unwrapNames(unsupported) == ["fallback"])
    }

    @Test("L4: trySetStream reports storage/stream collisions and leaves the container unchanged")
    func trySetStreamCollisions() throws {
        var cfb = CFBContainer()
        cfb.setStream(Data([1]), atPath: "Storage/Leaf")
        let before = cfb

        #expect(throws: OfficeError.self) { try cfb.trySetStream(path: ["Storage"], data: Data([2])) }
        #expect(throws: OfficeError.self) { try cfb.trySetStream(path: ["Storage", "Leaf", "Child"], data: Data([3])) }
        #expect(throws: OfficeError.self) { try cfb.trySetStream(path: [], data: Data([4])) }
        #expect(throws: OfficeError.self) { try cfb.trySetStream(path: ["Storage", ""], data: Data([4])) }
        #expect(cfb == before)

        try cfb.trySetStream(path: ["Storage", "Leaf"], data: Data([5]))
        try cfb.trySetStream(path: ["New", "Nested", "Stream"], data: Data([6]))
        let reread = try CFBContainer(data: try cfb.serialize())
        #expect(reread.streamData(atPath: "Storage/Leaf") == Data([5]))
        #expect(reread.streamData(atPath: "New/Nested/Stream") == Data([6]))
    }

    @Test("Lazily formatted attribute error labels still name the attribute")
    func attributeErrorLabel() throws {
        let element = XMLElement("root", attributes: [XMLAttribute("bad", "x\u{1}y")], children: [])
        do {
            _ = try XMLWriter.serializeElement(element)
            Issue.record("expected damaged")
        } catch {
            guard case OfficeError.damaged(let reason, _) = error else {
                Issue.record("unexpected \(error)")
                return
            }
            #expect(reason.contains("attribute 'bad'"))
        }
    }
}
