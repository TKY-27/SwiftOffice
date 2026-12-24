import Foundation
import Testing
@testable import SwiftOffice
@testable import SwiftOfficeCore

/// Defects that the fuzzers in the folder `Fuzz` found.
@Suite("Fuzz regressions")
struct FuzzRegressionTests {
    @Test("Very repetitive parts are saved so that readers do not take the file for a ZIP bomb")
    func repetitiveParts() throws {
        let part = Data(String(repeating: "<table:table-cell/>", count: 500_000).utf8)
        let saved = try ZIPArchive(entries: [ZIPEntry(path: "content.xml", data: part)]).serialize()
        #expect(saved.count < part.count / 50)
        #expect(try ZIPArchive(data: saved).entries.first?.decodedData() == part)
        #expect(try StreamingZIPArchive(data: saved).readAllData(path: "content.xml") == part)
        #expect(try PureDeflateCodec.inflate(ZIPArchive.deflateWithinRatio(part), maxCompressionRatio: 100) == part)
    }
}
