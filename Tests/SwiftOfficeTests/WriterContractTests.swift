import Foundation
import Testing
@testable import SwiftOfficeCore

@Suite struct WriterContractTests {
    @Test func xmlWhitespaceAndQuotes() throws {
        let text = "a\t\n\r\"&<>"
        let element = SwiftOfficeCore.XMLElement("文a", [("値b", text)], text: text)
        let encoded = try XMLWriter.serializeElement(element)
        #expect(encoded == "<文a 値b=\"a&#9;&#10;&#13;&quot;&amp;&lt;&gt;\">a\t\n&#13;\"&amp;&lt;&gt;</文a>")
    }

    @Test func zipLimitsAreInclusive() throws {
        let path = String(repeating: "a", count: 65_535)
        let archive = ZIPArchive(entries: [ZIPEntry(path: path, data: Data([1, 2]), compress: false)])
        let size = 30 + 46 + 22 + 2 * 65_535 + 2
        let exact = SecurityLimits(maxArchiveSize: size, maxTotalUncompressedSize: 2)
        #expect(try archive.serialize(limits: exact).count == size)
        #expect(throws: OfficeError.self) { try archive.serialize(limits: SecurityLimits(maxTotalUncompressedSize: 1)) }
        #expect(try archive.serialize(limits: SecurityLimits(maxEntryUncompressedSize: 2)).count == size)
        #expect(throws: OfficeError.self) { try archive.serialize(limits: SecurityLimits(maxEntryUncompressedSize: 1)) }
        // When the local record fits exactly, report the final size including the directory.
        let local = 30 + 65_535 + 2
        let error = OfficeError.limitExceeded("Serialized archive size (\(size) bytes) exceeds limit of \(local) bytes")
        #expect(throws: error) {
            try archive.serialize(limits: SecurityLimits(maxArchiveSize: local))
        }
    }

    @Test func zip64Headers() throws {
        let archive = ZIPArchive(entries: [ZIPEntry(path: "a", data: Data([1, 2]), compress: false)])
        let data = try archive.serialize(forceZIP64: true)
        #expect(Array(data[18..<26]) == Array(repeating: 255, count: 8))
        #expect(Array(data[31..<35]) == [1, 0, 16, 0])
        #expect(data.word(35) == 2 && data.word(43) == 2)
        let central = 30 + 1 + 20 + 2
        #expect(Array(data[(central + 32)..<(central + 42)]) == Array(repeating: 0, count: 10))
        let end = central + 46 + 1 + 28
        #expect(data.word(end) == 0x0606_4B50)
        #expect(data.word(end + 12) == 0x002D_002D)
    }

    @Test func miniStreamAndDirectory() throws {
        var container = CFBContainer()
        let bytes = Data((0..<900).map { UInt8(truncatingIfNeeded: $0) })
        container.setStream(bytes, atPath: "A")
        let data = try container.serialize()
        #expect(data.word(24) == 0x0003_003E)
        #expect(data.word(48) == 0)
        #expect(data.word(68) == 0xFFFF_FFFE)
        for offset in [0x44, 0x48, 0x4C] {
            #expect(data.word(512 + 2 * 128 + offset) == UInt32.max)
        }
        #expect(try CFBContainer(data: data).streamData(atPath: "A") == bytes)
    }

    @Test func firstDIFATSector() throws {
        var container = CFBContainer()
        // One directory sector and 13,968 stream sectors need 110 FAT sectors.
        container.setStream(Data(repeating: 1, count: 13_968 * 512), atPath: "A")
        let data = try container.serialize()
        #expect(data.word(44) == 110)
        #expect(data.word(60) == 0xFFFF_FFFE)
        #expect(data.word(68) == 14_079)
        #expect(data.word(72) == 1)
        #expect(data.word(76 + 108 * 4) == 14_077)
        let sector = 14_080 * 512
        #expect(data.word(sector) == 14_078)
        #expect(data.word(sector + 4) == UInt32.max)
        #expect(data.word(sector + 508) == 0xFFFF_FFFE)
    }
}

private extension Data {
    func word(_ offset: Int) -> UInt32 {
        withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self)) }
    }
}
