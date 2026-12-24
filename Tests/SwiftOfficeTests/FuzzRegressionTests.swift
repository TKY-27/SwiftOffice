import Foundation
import Testing
@testable import SwiftOffice
@testable import SwiftOfficeCore
import SwiftPPTX
import SwiftXLSX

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

    @Test("Two relationships with one ID do not stop the program")
    func duplicateRelationshipIDs() throws {
        let deck = try Presentation(slides: [Slide(title: "First")]).data()
        var archive = try ZIPArchive(data: deck)
        let index = try #require(archive.entries.firstIndex { $0.path == "ppt/_rels/presentation.xml.rels" })
        let markup = String(decoding: try archive.entries[index].decodedData(), as: UTF8.self)
        let relationship = try #require(markup.range(of: "<Relationship [^>]*/>", options: .regularExpression))
        let doubled = markup.replacingCharacters(in: relationship, with: markup[relationship] + markup[relationship])
        archive.entries[index].payload = .uncompressed(Data(doubled.utf8))
        #expect(try OfficeDocument(data: archive.serialize()).plainText().contains("First"))
    }

    @Test("A merged range as large as the sheet is converted without visiting its cells", .timeLimit(.minutes(1)))
    func hugeMergedRange() throws {
        var sheet = Worksheet(name: "S", rows: [["a", "b", "c", "d"], ["e", "f", "g", "h"]])
        sheet.mergedRanges = [try CellRange("B1:C2"), try CellRange("A4:XFD1048576")]
        let ods = try OfficeDocument(Workbook(sheets: [sheet])).convertData(to: .ods)
        guard case .spreadsheet(let book) = try OfficeDocument(data: ods) else { throw OfficeError.missingPart("workbook") }
        #expect(book.sheets[0].mergedRanges == sheet.mergedRanges)
        #expect(book.sheets[0]["D2"]?.value == .text("h"))
        #expect(book.sheets[0]["C2"]?.value == .text("g"))
    }

    @Test("Widths of all columns take little space in OpenDocument and come back")
    func widthsOfAllColumns() throws {
        var sheet = Worksheet(name: "S", rows: [["a"]])
        for column in 1...16_384 { sheet.columnWidths[column] = 20 }
        sheet.hiddenColumns = [300]
        let ods = try OfficeDocument(Workbook(sheets: [sheet])).convertData(to: .ods)
        let content = try StreamingZIPArchive(data: ods).readAllData(path: "content.xml")
        #expect(content.count < 20_000)
        guard case .spreadsheet(let book) = try OfficeDocument(data: ods) else { throw OfficeError.missingPart("workbook") }
        #expect(book.sheets[0].columnWidths.count == 16_384)
        #expect(book.sheets[0].columnWidths[16_384] == 20)
        #expect(book.sheets[0].hiddenColumns == [300])
    }

    @Test("Thousands of equal merged ranges are reported once each, not once for each pair")
    func manyOverlappingRanges() throws {
        var sheet = Worksheet(name: "S", rows: [["a"]])
        sheet.mergedRanges = Array(repeating: try CellRange("A1:C9"), count: 2_000) + [try CellRange("D1:E2"), try CellRange("E2:F3")]
        let found = Workbook(sheets: [sheet]).validate().issues.filter { $0.code == "XLSX_OVERLAPPING_MERGES" }
        #expect(found.count == 2_000)
        #expect(found.last?.message.contains("D1:E2 and E2:F3") == true)
    }
}
