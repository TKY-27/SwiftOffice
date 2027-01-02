import Foundation
import Testing
import SwiftOfficeCore
@testable import SwiftXLSX

@Suite struct ReferenceContractTests {
    @Test func renamedCopyIsTheOnlySheetWithLocalEdits() {
        let original = Worksheet(name: "Data")
        var sheets = [original, original]
        sheets[1].name = "Copy"
        let edits = SheetRenames.take(from: &sheets, epoch1904: false)
        #expect(edits.all.isEmpty)
        #expect(edits.own.count == 1)
        #expect(edits.own[1]?.formula("Data!A1") == "Copy!A1")
    }

    @Test func externalPivotSourceKeepsItsSheet() throws {
        var source = SwiftOfficeCore.XMLElement("worksheetSource", [("r:id", "rId1"), ("sheet", "Data")])
        let edits = SheetRenames(names: ["data": "Results"])
        #expect(!edits.patch(&source))
        #expect(source[attribute: "sheet"] == "Data")
    }

    @Test func validationCountsDistinctWarningsPerExpression() throws {
        let table = SpreadsheetTable(name: "Sales", sheetName: "Data", range: try CellRange("A1:A2"), columnNames: ["Net"])
        var sheet = Worksheet(name: "Data", rows: [["Net"], [1]], tables: [table])
        sheet.dataValidations = [.init(ranges: [], formula1: "[@Net]")]
        let book = Workbook(sheets: [sheet], definedNames: ["Sum": "Lost[Net]+Lost[Net]"])
        let warnings = book.validate().issues
        #expect(warnings.filter { $0.code == "XLSX_MISSING_TABLE_REFERENCE" }.count == 1)
        #expect(warnings.contains { $0.code == "XLSX_AMBIGUOUS_TABLE_REFERENCE" })
    }

    @Test func savingWithoutRenamesDoesNotReadUnusedDrawingXML() throws {
        let book = Workbook(sheets: [Worksheet(name: "Data")])
        var package = try OPCPackage(data: book.data())
        let path = "/xl/drawings/unused.xml"
        let drawing = Data(("<drawing>" + String(repeating: "<shape/>", count: 1000) + "</drawing>").utf8)
        package.setBinaryPart(path, data: drawing)
        let loaded = try Workbook(data: package.serialize())
        let saved = try loaded.data(isReproducible: true, limits: SecurityLimits(maxXMLNodeCount: 500))
        #expect(try OPCPackage(data: saved).partData(path) == drawing)
    }

    @Test func renameLeavesUnrelatedSheetAndDrawingBytesIntact() throws {
        let book = Workbook(sheets: [Worksheet(name: "Data"), Worksheet(name: "Other", rows: [["Important!"]])])
        var package = try OPCPackage(data: book.data())
        let path = "/xl/worksheets/sheet2.xml"
        let drawing = "/xl/drawings/object.bin"
        let raw = try #require(package.partData(path))
        let original = raw + Data("\n<!-- preserved! -->".utf8)
        package.setBinaryPart(path, data: original)
        package.setBinaryPart(drawing, defaultExtensionType: ("bin", "application/octet-stream"), data: Data([1, 2]))
        var loaded = try Workbook(data: package.serialize())
        loaded.sheets[0].name = "Results"
        let saved = try OPCPackage(data: loaded.data())
        #expect(saved.partData(path) == original)
        #expect(saved.partData(drawing) == Data([1, 2]))
    }
}
