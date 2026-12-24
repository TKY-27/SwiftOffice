import Foundation
import Testing
@testable import SwiftOfficeCore

@Suite struct StreamingDeflaterAndArchiveSpeedTests {
    @Test func streamingDeflaterEmptyTinyAndChunkBoundaries() throws {
        let sizes = [0, 1, 2, 7, 65_535, 65_536, 65_537, 131_072, 200_000]
        for size in sizes {
            let payload = Data((0..<size).map { UInt8(($0 * 31 + 7) & 0xFF) })
            let deflater = try StreamingDeflater()
            if size > 0 {
                // Feed in varied chunk sizes including empty writes to test boundary transitions.
                try deflater.write([UInt8]())
                try deflater.write(Data())
                let split = size / 3
                if split > 0 { try deflater.write(Array(payload.prefix(split))) }
                try deflater.write(payload.dropFirst(split))
            }
            let slice = try deflater.finish()
            #expect(slice.uncompressedSize == size)
            #expect(slice.crc32 == CRC32.checksum(payload))
            if size == 0 {
                #expect(slice.method == ZIPArchive.methodStored)
                #expect(slice.rawCompressed.isEmpty)
            } else {
                #expect(slice.method == ZIPArchive.methodDeflate)
                let inflated = try Compression.inflate(
                    slice.rawCompressed,
                    maxUncompressedSize: max(size, 1),
                    maxCompressionRatio: SecurityLimits.standard.maxCompressionRatio
                )
                #expect(inflated == payload)
            }
        }
    }

    @Test func streamingDeflaterRejectsHostileUseAfterFinish() throws {
        let deflater = try StreamingDeflater()
        try deflater.write(Array("hello".utf8))
        _ = try deflater.finish()
        #expect(throws: OfficeError.self) {
            try deflater.write(Array("more".utf8))
        }
        #expect(throws: OfficeError.self) {
            try deflater.write(Data([1, 2, 3]))
        }
        #expect(throws: OfficeError.self) {
            _ = try deflater.finish()
        }
    }

    @Test func xmlWriterBufferMatchesStringOutput() throws {
        let samples: [SwiftOfficeCore.XMLElement] = [
            SwiftOfficeCore.XMLElement("empty"),
            SwiftOfficeCore.XMLElement("c", attributes: [
                XMLAttribute("r", "A1"),
                XMLAttribute("t", "str")
            ], children: [
                .element(SwiftOfficeCore.XMLElement("v", children: [.text("a < b & \"c\" > 'd' \r\n\t日本語")]))
            ])
        ]
        for element in samples {
            var buf: [UInt8] = []
            try XMLWriter.writeElement(element, into: &buf)
            let viaDoc = try XMLWriter.serialize(SwiftOfficeCore.XMLDocument(root: element))
            let expected = String(decoding: viaDoc, as: UTF8.self)
                .replacingOccurrences(of: "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n", with: "")
            #expect(String(decoding: buf, as: UTF8.self) == expected)
        }
    }
}
