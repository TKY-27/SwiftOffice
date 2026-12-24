import Foundation
import Testing
@testable import SwiftOfficeCore
@testable import SwiftOfficeRender
@testable import SwiftXLSX

/// The error that `work` throws. In Swift 6.0, `#expect(throws:)` does not return it.
func officeError(of work: () throws -> Void) -> OfficeError? {
    do {
        try work()
        return nil
    } catch {
        return error as? OfficeError
    }
}

/// What people read when a workbook cannot be saved.
@Suite struct SavingErrorTests {
    @Test func errorsNameTheCellAndTheValue() throws {
        var sheet = Worksheet(name: "Costs", rows: [[1]])
        sheet["B2"] = Cell("x", style: CellStyle(fontColor: "red"))
        let book = Workbook(sheets: [Worksheet(name: "First"), sheet])
        let issue = try #require(book.validate().issues.first { $0.code == "XLSX_INVALID_COLOR" })
        #expect(issue.location == .sheet(1, name: "Costs", cell: "B2") && issue.message.contains("'red'"))
        #expect(throws: OfficeError.invalidContent(ValidationReport(issues: [issue]))) { try book.data() }

        for value in [CellValue.number(.nan), .number(-.infinity)] {
            let error = officeError { _ = try Workbook(sheets: [Worksheet(name: "S", rows: [[Cell(value)]])]).data() }
            #expect(error?.description.contains("The number in A1 is infinite or not a number.") == true)
        }
    }

    #if !os(WASI) // The library opens and saves no files there.
    @Test func aMissingFolderIsNamed() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let error = officeError {
            try Workbook(sheets: [Worksheet(name: "S")]).write(to: folder.appendingPathComponent("a.xlsx"))
        }
        #expect(error?.description.contains(folder.lastPathComponent) == true)
        #expect(error?.description.lowercased().contains("temporary file") == false)
    }
    #endif
}

/// The XML that Excel needs for links, page setup and conditional formats, and what saving refuses.
@Suite("Worksheet saving")
struct WorksheetSavingTests {
    private static let sheetPath = "/xl/worksheets/sheet1.xml"

    private static func sheet(of book: Workbook) throws -> (root: SwiftOfficeCore.XMLElement, links: [OPCRelationship]) {
        let package = try OPCPackage(data: book.data())
        let part = try #require(try package.xmlPart(sheetPath))
        return (part.root, package.relationships(for: sheetPath).filter { $0.type.hasSuffix("/hyperlink") })
    }

    /// A one-sheet workbook whose worksheet XML is changed after saving.
    private static func workbook(_ sheet: Worksheet, _ change: (inout OPCPackage, inout String) -> Void) throws -> Workbook {
        var package = try OPCPackage(data: Workbook(sheets: [sheet]).data())
        var xml = String(decoding: try #require(package.partData(sheetPath)), as: UTF8.self)
        change(&package, &xml)
        package.setBinaryPart(sheetPath, contentType: SpreadsheetXML.content + "worksheet+xml", data: Data(xml.utf8))
        return try Workbook(data: package.serialize())
    }

    // MARK: Links

    @Test("Addresses and files become external links, places in the workbook do not", arguments: [
        ("https://example.com/a?b=1#part", "https://example.com/a?b=1", "part"),
        ("mailto:info@example.com?subject=Hello!", "mailto:info@example.com?subject=Hello!", nil),
        ("tel:+81-3-0000-0000", "tel:+81-3-0000-0000", nil),
        ("other.xlsx#Sheet1!A1", "other.xlsx", "Sheet1!A1"),
        ("reports/my file.pdf", "reports/my%20file.pdf", nil),
        ("'My sheet.v2'!A1:B2", nil, "'My sheet.v2'!A1:B2"),
        ("Sheet1!$A$1", nil, "Sheet1!$A$1"),
        ("A1:B2", nil, "A1:B2"),
        ("A:C", nil, "A:C"),
        ("Sales[[Region]:[Total]]", nil, "Sales[[Region]:[Total]]"),
        ("Total", nil, "Total"),
        ("#my.name", nil, "my.name")
    ] as [(String, String?, String?)])
    func linkTargets(link: String, target: String?, location: String?) throws {
        var sheet = Worksheet(name: "Sheet1")
        sheet["A1"] = Cell("text", hyperlink: link)
        let saved = try Self.sheet(of: Workbook(sheets: [sheet]))
        let node = try #require(saved.root.firstChild(localName: "hyperlinks")?.firstChild(localName: "hyperlink"))
        #expect(saved.links.map(\.target) == [target].compactMap(\.self))
        #expect(!saved.links.contains { !$0.isExternal })
        #expect(node[attribute: "location"] == location)
    }

    @Test("Adding a link keeps the tips and the targets of the others")
    func otherLinksStay() throws {
        var sheet = Worksheet(name: "Sheet1")
        for address in ["A1", "A2", "A3"] { sheet[address] = Cell(.text(address), hyperlink: "https://example.com/\(address)") }
        var book = try Self.workbook(sheet) { package, xml in
            xml = xml.replacingOccurrences(of: "ref=\"A1\"", with: "ref=\"A1\" tooltip=\"A tip\"")
            // A target without any sign of being a file.
            for index in package.relationshipsByPart[Self.sheetPath]?.indices ?? 0..<0
            where package.relationshipsByPart[Self.sheetPath]?[index].target == "https://example.com/A2" {
                package.relationshipsByPart[Self.sheetPath]?[index].target = "README"
            }
        }
        #expect(book.sheets[0]["A2"]?.hyperlink == "README")
        book.sheets[0]["A3"]?.hyperlink = nil
        book.sheets[0]["B1"] = Cell("new", hyperlink: "Sheet1!A1")

        let saved = try Self.sheet(of: book)
        let nodes = try #require(saved.root.firstChild(localName: "hyperlinks")).children(localName: "hyperlink")
        #expect(nodes.map { $0[attribute: "ref"] } == ["A1", "A2", "B1"])
        #expect(nodes[0][attribute: "tooltip"] == "A tip")
        #expect(Set(saved.links.map(\.target)) == ["https://example.com/A1", "README"])
        let reopened = try Workbook(data: book.data()).sheets[0]
        #expect(reopened.cells.mapValues(\.hyperlink) == book.sheets[0].cells.mapValues(\.hyperlink))
    }

    // MARK: Page setup

    @Test("A changed page setup drops old values and keeps what the model does not know")
    func pageSetupCanBeReset() throws {
        var sheet = Worksheet(name: "Sheet1")
        sheet["A1"] = "text"
        sheet.pageSetup = WorksheetPageSetup(
            orientation: .landscape, fitToWidth: 1, margins: WorksheetPageMargins(left: 2, right: 2, top: 2, bottom: 2)
        )
        let book = try Self.workbook(sheet) { _, xml in
            xml = xml.replacingOccurrences(of: "<pageSetup ", with: "<pageSetup copies=\"3\" ")
            xml = xml.replacingOccurrences(of: "<pageSetUpPr ", with: "<pageSetUpPr autoPageBreaks=\"0\" ")
        }
        func saved(_ setup: WorksheetPageSetup?) throws -> SwiftOfficeCore.XMLElement {
            var changed = book
            changed.sheets[0].pageSetup = setup
            return try Self.sheet(of: changed).root
        }

        let reset = try saved(WorksheetPageSetup())
        #expect(reset.firstChild(localName: "pageMargins") == nil)
        #expect(reset.firstChild(localName: "pageSetup")?.attributes.map(\.name) == ["copies"])
        let fit = reset.firstChild(localName: "sheetPr")?.firstChild(localName: "pageSetUpPr")
        #expect(fit?.attributes.map(\.name) == ["autoPageBreaks"])

        #expect(try saved(nil).firstChild(localName: "pageSetup") == nil)

        var portrait = try #require(book.sheets[0].pageSetup)
        portrait.orientation = .portrait
        let turned = try saved(portrait)
        #expect(turned.firstChild(localName: "pageSetup")?[attribute: "copies"] == "3")
        #expect(turned.firstChild(localName: "sheetPr")?.firstChild(localName: "pageSetUpPr")?[attribute: "fitToPage"] == "1")
    }

    // MARK: Conditional formats

    @Test("Rules about text and errors get the formula that Excel needs", arguments: [
        (.containsText, "NOT(ISERROR(SEARCH(\"a\"\"b\",B2)))", "containsText"),
        (.notContainsText, "ISERROR(SEARCH(\"a\"\"b\",B2))", "notContains"),
        (.beginsWith, "LEFT(B2,LEN(\"a\"\"b\"))=\"a\"\"b\"", "beginsWith"),
        (.endsWith, "RIGHT(B2,LEN(\"a\"\"b\"))=\"a\"\"b\"", "endsWith"),
        (.containsErrors, "ISERROR(B2)", nil),
        (.notContainsErrors, "NOT(ISERROR(B2))", nil)
    ] as [(ConditionalFormatRule.RuleType, String, String?)])
    func textRules(type: ConditionalFormatRule.RuleType, formula: String, textOperator: String?) throws {
        var sheet = Worksheet(name: "Sheet1")
        sheet.conditionalFormats = [ConditionalFormatRule(
            ranges: [try CellRange("B2:B9")], type: type, text: textOperator == nil ? nil : "a\"b",
            style: CellStyle(isBold: true)
        )]
        let book = Workbook(sheets: [sheet])
        let rule = try Self.sheet(of: book).root.firstChild(localName: "conditionalFormatting")?.firstChild(localName: "cfRule")
        #expect(rule?.firstChild(localName: "formula")?.textContent == formula)
        #expect(rule?[attribute: "operator"] == textOperator)

        // The formula follows a change of the range after reading.
        var reopened = try Workbook(data: book.data())
        #expect(reopened.sheets[0].conditionalFormats == sheet.conditionalFormats)
        reopened.sheets[0].conditionalFormats[0].ranges = [try CellRange("C5:C9")]
        let moved = try Self.sheet(of: reopened).root.firstChild(localName: "conditionalFormatting")
        let movedFormula = moved?.firstChild(localName: "cfRule")?.firstChild(localName: "formula")?.textContent
        #expect(movedFormula == formula.replacingOccurrences(of: "B2", with: "C5"))
    }

    // MARK: Validation

    private static let refused: [(String, @Sendable (inout Worksheet) -> Void)] = [
        ("XLSX_TEXT_TOO_LONG", { $0["A1"] = Cell(.text(String(repeating: "x", count: 32_768))) }),
        ("XLSX_INVALID_NUMBER", { $0["A1"] = Cell(.number(.nan)) }),
        ("XLSX_INVALID_FORMULA", { $0["A1"] = Cell(.blank, formula: "=") }),
        ("XLSX_INVALID_FORMULA", { $0["A1"] = Cell(.blank, formula: "SUM(A2:A3") }),
        ("XLSX_INVALID_FORMULA", { $0["A1"] = Cell(.blank, formula: String(repeating: "1+", count: 4096) + "1") }),
        ("XLSX_INVALID_STYLE", { $0["A1"] = Cell("x", style: CellStyle(textRotation: 120)) }),
        ("XLSX_INVALID_STYLE", { $0["A1"] = Cell("x", style: CellStyle(fontSize: 500)) }),
        ("XLSX_INVALID_COLUMN_WIDTH", { $0.columnWidths[1] = 300 }),
        ("XLSX_INVALID_ROW_HEIGHT", { $0["A1"] = "x"; $0.rowHeights[1] = 500 }),
        ("XLSX_INVALID_IMAGE", { sheet in
            let svg = ImageAsset(data: Data("<svg xmlns='http://www.w3.org/2000/svg'/>".utf8))
            sheet.addPicture(svg, at: CellAddress(uncheckedRow: 1, column: 1), size: OfficeSize(width: .pt(9), height: .pt(9)))
        })
    ]

    @Test("validate() reports everything that saving refuses", arguments: refused.indices)
    func validationMatchesSaving(index: Int) throws { // Xcode mixes up arguments that are functions.
        let (code, damage) = Self.refused[index]
        var sheet = Worksheet(name: "Sheet1")
        damage(&sheet)
        let book = Workbook(sheets: [sheet])
        #expect(book.validate().errors.map(\.code) == [code])
        #expect(throws: (any Error).self) { try book.data() }
    }

    @Test("An invalid formula that a file contains does not stop a save")
    func importedInvalidFormulaStays() throws {
        var package = try OPCPackage(data: Workbook(sheets: [Worksheet(name: "S", rows: [[Cell(1, formula: "SUM(B1:B2)")]])]).data())
        let part = "/xl/worksheets/sheet1.xml"
        let xml = String(decoding: try #require(package.partData(part)), as: UTF8.self)
        package.setBinaryPart(part, data: Data(xml.replacingOccurrences(of: "SUM(B1:B2)", with: "SUM(B1:B2").utf8))
        var book = try Workbook(data: package.serialize())
        book.sheets[0]["A1"]?.style.isBold = true
        #expect(try Workbook(data: book.data()).sheets[0]["A1"]?.formula == "SUM(B1:B2")
        book.sheets[0]["A1"]?.formula = "SUM(B1:B3"
        #expect(throws: OfficeError.self) { try book.data() }
    }

    #if !os(WASI) // The library opens and saves no files there.
    @Test("The streaming writer refuses invalid formulas")
    func streamedInvalidFormula() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".xlsx")
        let writer = try StreamingXLSXWriter(url: url)
        #expect(throws: OfficeError.self) {
            try writer.writeRow([StreamingCell(column: 1, value: .blank, formula: "SUM(A2:A3")])
        }
    }
    #endif

    @Test("Values at the limits are valid and can be saved")
    func limitsAreAllowed() throws {
        var sheet = Worksheet(name: "Sheet1")
        sheet["A1"] = Cell(.text(String(repeating: "x", count: 32_767)), style: CellStyle(textRotation: -90))
        sheet["A2"] = Cell("x", style: CellStyle(fontSize: 409, textRotation: 255))
        sheet["A3"] = Cell("x", style: CellStyle(textRotation: 0))
        sheet.columnWidths[1] = 255
        sheet.rowHeights[1] = 409.5
        let book = Workbook(sheets: [sheet])
        #expect(book.validate().errors.isEmpty)
        #expect(try Workbook(data: book.data()).sheets[0].columnWidths[1] == 255)
    }

    @Test("Sizes beyond the limits of Excel stay as they were in the file")
    func importedSizesStay() throws {
        var sheet = Worksheet(name: "Sheet1")
        sheet["A1"] = "x"
        sheet.columnWidths[1] = 20
        sheet.rowHeights[1] = 20
        var book = try Self.workbook(sheet) { _, xml in
            xml = xml.replacingOccurrences(of: "width=\"20.0\"", with: "width=\"300\"")
            xml = xml.replacingOccurrences(of: "ht=\"20.0\"", with: "ht=\"627\"")
        }
        book.sheets[0]["B1"] = "new"
        book.sheets[0].columnWidths[2] = 10
        #expect(book.validate().errors.isEmpty)
        let saved = try Workbook(data: book.data()).sheets[0]
        #expect(saved.columnWidths == [1: 300, 2: 10])
        #expect(saved.rowHeights == [1: 627])
    }

    @Test("Numbers and sizes far outside every range are shown and exported", arguments: [
        "General", "# ?/?", "?/8", "yyyy-mm-dd hh:mm", "[h]:mm:ss", "[$-411]ggge", "[DBNum1]0", "0.00E+00", "0.0,,%", "@"
    ])
    func extremeNumbers(format: String) throws {
        var sheet = Worksheet(name: "Sheet1")
        for (row, number) in [1e300, -1e300, 1e19, 9.3e18, 2_958_466, 5e6, 1e-300].enumerated() {
            sheet[row + 1, 1] = Cell(.number(number), style: CellStyle(numberFormat: format))
        }
        sheet.conditionalFormats = [ConditionalFormatRule(
            ranges: [try CellRange("A1:A7")], type: .colorScale, colorScaleColors: ["FF0000", "00FF00"]
        )]
        let book = try Self.workbook(sheet) { _, xml in
            let views = "<sheetViews><sheetView workbookViewId=\"0\"><pane xSplit=\"INF\" ySplit=\"1e308\" state=\"frozen\"/>"
                + "</sheetView></sheetViews><cols><col min=\"1\" max=\"1\" width=\"1e308\"/></cols><sheetData>"
            xml = xml.replacingOccurrences(of: "<sheetData>", with: views)
        }
        let html = String(decoding: try book.pages().export(.html), as: UTF8.self)
        #expect(html.contains("<svg"))
        let stream = try StreamingXLSXReader(data: book.data()).rows()
        var values: [CellValue] = []
        while let row = try stream.nextRow() { values += row.cells.map(\.value) }
        #expect(values == (1...7).map { book.sheets[0][$0, 1]?.value ?? .blank })
    }

    @Test("A pivot table without its worksheet is reported until refreshPivotTables() creates it")
    func pivotNeedsItsSheet() throws {
        var sheet = Worksheet(name: "Data")
        sheet["A1"] = "Region"
        sheet["B1"] = "Sales"
        sheet["A2"] = "North"
        sheet["B2"] = 5
        var book = Workbook(sheets: [sheet])
        book.pivotTables = [PivotTable(
            name: "Summary", sourceSheetName: "Data", sourceRange: try CellRange("A1:B2"), targetSheetName: "Pivot",
            targetOrigin: try CellAddress("A1"), rowFields: ["Region"], valueFields: [.init(sourceColumn: "Sales")]
        )]
        #expect(book.validate().errors.map(\.code) == ["XLSX_PIVOT_SHEET_MISSING"])
        #expect(throws: OfficeError.self) { try book.data() }
        try book.refreshPivotTables()
        #expect(book.validate().errors.isEmpty)
        // In a file, the source of a pivot table can be somewhere else.
        var saved = try Workbook(data: book.data())
        saved.sheets.removeAll { $0.name == "Data" }
        #expect(saved.pivotTables.count == 1)
        #expect(saved.validate().errors.isEmpty)
        #expect(throws: Never.self) { try saved.data() }
    }

    #if !os(WASI) // The library opens and saves no files there.
    @Test("The streaming writer refuses text that is too long and can go on")
    func streamingTextLimit() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).xlsx")
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = try StreamingXLSXWriter(url: url)
        #expect(throws: OfficeError.self) { try writer.writeRow([.text(String(repeating: "x", count: 32_768))]) }
        try writer.writeRow([.text("kept")])
        try writer.finish()
        #expect(try Workbook(contentsOf: url).sheets[0].cells.count == 1)
    }
    #endif
}
