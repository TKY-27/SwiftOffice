import Foundation
@testable import SwiftOffice
import Testing

/// Opening and saving through the models themselves, and writes that must not lose data.
@Suite("Model API")
struct ModelAPITests {
    #if !os(WASI) // The library opens and saves no files there.
    private func withFolder(_ body: (URL) throws -> Void) throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try body(folder)
    }

    @Test func everyModelOpensAndSavesWithAPassword() throws {
        let word = WordDocument(blocks: [.paragraph("secret")])
        let book = Workbook(sheets: [Worksheet(name: "S", rows: [["secret"]])])
        let deck = Presentation(slides: [Slide(title: "secret")])
        try withFolder { folder in
            let files = ["a.docx", "a.xlsx", "a.pptx"].map(folder.appendingPathComponent)
            try word.write(to: files[0], password: "p")
            try book.write(to: files[1], password: "p")
            try deck.write(to: files[2], password: "p")
            for file in files {
                #expect(OOXMLCrypto.isEncryptedOOXML(try Data(contentsOf: file)))
                #expect(try OfficeDocument(contentsOf: file, password: "p").plainText().contains("secret"))
            }
            #expect(try WordDocument(contentsOf: files[0], password: "p").plainText().contains("secret"))
            #expect(try Workbook(contentsOf: files[1], password: "p").sheets[0]["A1"]?.value == .text("secret"))
            #expect(try Presentation(contentsOf: files[2], password: "p").slides[0].title == "secret")
            #expect(throws: OfficeError.self) { try Workbook(contentsOf: files[1], password: "wrong") }
            #expect(throws: OfficeError.self) { try Workbook(contentsOf: files[1]) }
        }
        // A password for a file that has none is not an error.
        #expect(try Workbook(data: book.data(), password: "p").sheets.count == 1)
    }
    #endif

    @Test func anEmptyPasswordNeverSavesAnUnprotectedFile() throws {
        let word = WordDocument(blocks: [.paragraph("x")])
        let documents: [OfficeDocument] = [
            .word(word), .spreadsheet(Workbook(sheets: [Worksheet(name: "S")])), .presentation(Presentation(slides: [Slide(title: "x")]))
        ]
        for (document, target) in zip(documents, ["docx", "xlsx", "pptx"]) {
            #expect(throws: OfficeError.self) { try document.data(password: "") }
            #expect(throws: OfficeError.self) { try document.convertData(to: target, password: "") }
        }
        #expect(throws: OfficeError.self) { try word.data(password: "") }
    }

    @Test func aProtectedFileIsInspectedWithItsPassword() throws {
        let data = try Workbook(sheets: [Worksheet(name: "S")]).data(password: "p")
        #expect(try OfficeDocument.inspect(data: data).parts.contains { $0.contains("worksheet") } == false)
        #expect(try OfficeDocument.inspect(data: data, password: "p").parts.contains { $0.contains("worksheet") })
        #expect(throws: OfficeError.wrongPassword) { try OfficeDocument.inspect(data: data, password: "x") }
        #expect(throws: OfficeError.passwordRequired) { try OOXMLCrypto.decrypt(data, password: "") }
    }

    @Test func aVariantOfAnotherFormatIsNotTaken() throws {
        #expect(WordDocument(blocks: [], variant: .xlsx).variant == .docx)
        #expect(Workbook(sheets: [], variant: .pptx).variant == .xlsx)
        #expect(Presentation(variant: .docx).variant == .pptx && Presentation(variant: .potx).variant == .potx)
    }

    /// Excel repairs or refuses such workbooks, and `validate()` always said so.
    @Test func sheetsWithImpossibleSizesAndMergesAreNotSaved() throws {
        func code(_ change: (inout Worksheet) throws -> Void) throws -> String? {
            var sheet = Worksheet(name: "S", rows: [[1]])
            try change(&sheet)
            do {
                _ = try Workbook(sheets: [sheet]).data()
                return nil
            } catch OfficeError.invalidContent(let report) { return report.errors.first?.code }
        }
        #expect(try code { $0.columnWidths[0] = 5 } == "XLSX_INVALID_COLUMN_WIDTH")
        #expect(try code { $0.columnWidths[1] = .nan } == "XLSX_INVALID_COLUMN_WIDTH")
        #expect(try code { $0.rowHeights[1] = 900 } == "XLSX_INVALID_ROW_HEIGHT")
        let merges = try ["C1:D9", "A2:B2", "A3:B9"].map { try CellRange($0) }
        #expect(try code { $0.mergedRanges = merges } == nil)
        #expect(try code { $0.mergedRanges = merges + [try CellRange("B9:B12")] } == "XLSX_OVERLAPPING_MERGES")
        #expect(try code { sheet in sheet.mergedRanges = try (1...50_000).map { try CellRange("A\($0):B\($0)") } } == nil)
    }

    @Test func templatesOpenAndMacroFilesDoNot() throws {
        let document = OfficeDocument.word(WordDocument(blocks: [.paragraph("x")]))
        #expect(try OfficeDocument(data: document.convertData(to: "dotx")).format == .word)
        #expect(throws: OfficeError.self) { try OfficeDocument(data: document.convertData(to: "docm")) }
    }

    @Test func aSheetCanBeFilledThroughItsName() throws {
        var book = Workbook(sheets: [Worksheet(name: "A", rows: [["keep"]]), Worksheet(name: "B")])
        book[sheet: "a"]?["B1"] = "new"
        #expect(book.sheets[0]["A1"]?.value == .text("keep") && book.sheets[0]["B1"]?.value == .text("new"))
        book[sheet: "missing"]?["A1"] = "nowhere"
        #expect(book.sheets.map(\.name) == ["A", "B"])
        book[sheet: "C"] = Worksheet(name: "C")
        book[sheet: "B"] = nil
        #expect(book.sheets.map(\.name) == ["A", "C"])
    }

    #if !os(WASI) // The library opens and saves no files there.
    @Test func aStreamedFileAppearsOnlyWhenItIsComplete() throws {
        try withFolder { folder in
            let url = folder.appendingPathComponent("s.xlsx")
            func write(_ value: Double, finishes: Bool) throws {
                let writer = try StreamingXLSXWriter(url: url)
                try writer.writeRow([.number(value)])
                if finishes { try writer.finish() }
            }
            func names() throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: folder.path) }
            try write(1, finishes: false)
            #expect(try names().isEmpty)
            try write(2, finishes: true)
            try write(3, finishes: false)
            #expect(try Workbook(contentsOf: url).sheets[0]["A1"]?.value == .number(2))
            try write(4, finishes: true)
            #expect(try Workbook(contentsOf: url).sheets[0]["A1"]?.value == .number(4))
            #expect(try names() == ["s.xlsx"])
        }
    }
    #endif
}
