import Foundation
import Testing
@testable import SwiftOfficeCore
import SwiftXLSX

@Suite("Streaming DEFLATE and compression ratio")
struct DeflateStreamTests {
    @Test("deflateStream handles empty, tiny, boundary, and multi-chunk payloads identically to deflateWithinRatio")
    func emptyTinyBoundaryAndChunkedInputs() throws {
        // Empty input produces a stored 0-byte slice.
        let empty = try Compression.deflateStream { _ in }
        #expect(empty.method == ZIPArchive.methodStored)
        #expect(empty.uncompressedSize == 0)
        #expect(empty.crc32 == 0)
        #expect(empty.rawCompressed.isEmpty)

        // Single byte, 65_535, 65_536, and >256 KB (past trySingleShotCompress limit).
        let sizes = [1, 17, 65_535, 65_536, 300_000]
        for size in sizes {
            var payload = Data(count: size)
            payload.withUnsafeMutableBytes { buf in
                for i in 0..<size {
                    buf[i] = UInt8((i &* 31 &+ (i >> 8)) & 0xFF)
                }
            }
            let slice = try Compression.deflateStream { write in
                // Feed in uneven chunks including an empty chunk to exercise boundary handling.
                try Data().withUnsafeBytes(write)
                var offset = 0
                var step = 1
                while offset < payload.count {
                    let end = min(offset + step, payload.count)
                    try payload[offset..<end].withUnsafeBytes(write)
                    offset = end
                    step = min(step * 7, 40_960)
                }
            }
            #expect(slice.method == ZIPArchive.methodDeflate)
            #expect(slice.uncompressedSize == size)
            #expect(slice.crc32 == CRC32.checksum(payload))
            let inflated = try Compression.inflate(slice.rawCompressed, maxUncompressedSize: size)
            #expect(inflated == payload)
            let pureInflated = try PureDeflateCodec.inflate(slice.rawCompressed, maxUncompressedSize: size)
            #expect(pureInflated == payload)
        }
    }

    @Test("deflateStream enforces the same 100:1 ratio rule as ZIPArchive.deflateWithinRatio")
    func repetitiveStreamMatchesDeflateWithinRatio() throws {
        let part = Data(String(repeating: "<c r=\"A1\"><v>1</v></c>", count: 200_000).utf8)
        let streamed = try Compression.deflateStream { write in
            var offset = 0
            while offset < part.count {
                let end = min(offset + 32_768, part.count)
                try part[offset..<end].withUnsafeBytes(write)
                offset = end
            }
        }
        let expected = try ZIPArchive.deflateWithinRatio(part)
        #expect(streamed.rawCompressed == expected)
        #expect(streamed.uncompressedSize == part.count)
        #expect(streamed.crc32 == CRC32.checksum(part))
        #expect(streamed.uncompressedSize <= streamed.rawCompressed.count * 100)
        #expect(try PureDeflateCodec.inflate(streamed.rawCompressed, maxCompressionRatio: 100) == part)
    }

    @Test("A worksheet with one million equal cells saves within the 100:1 compression ratio limit and reopens")
    func oneMillionEqualCellsRespectsRatioLimit() throws {
        let rows = 20_000
        let cols = 50
        var sheet = Worksheet(name: "Equal")
        sheet.cells.reserveCapacity(rows * cols)
        let equalCell = Cell(.number(1))
        for row in 1...rows {
            for col in 1...cols {
                sheet.cells[try CellAddress(row: row, column: col)] = equalCell
            }
        }
        let book = Workbook(sheets: [sheet])
        let data = try book.data()

        let archive = try ZIPArchive(data: data)
        let entry = try #require(archive.entries.first { $0.path == "xl/worksheets/sheet1.xml" })
        if case .compressed(let slice) = entry.payload {
            #expect(slice.uncompressedSize > 20_000_000)
            #expect(slice.uncompressedSize <= slice.rawCompressed.count * 100)
        } else {
            Issue.record("Expected compressed worksheet entry")
        }
        let xml = try entry.decodedData()
        #expect(try StreamingZIPArchive(data: data).readAllData(path: "xl/worksheets/sheet1.xml") == xml)
    }
}
