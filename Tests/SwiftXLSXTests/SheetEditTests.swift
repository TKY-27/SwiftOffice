import Foundation
import SwiftOfficeCore
import Testing
@testable import SwiftXLSX

@Suite struct SheetEditTests {
    private let definition = "/xl/pivotTables/pivotTable1.xml"
    private let cache = "/xl/pivotCache/pivotCacheDefinition1.xml"

    private func pivotBook() throws -> Workbook {
        let data = Worksheet(name: "Data", rows: [
            ["Place", "Year", "Cost"], ["East", 2024, 1], ["Hidden", 2024, 2], ["East", 2025, 4], ["South", 2026, 8]
        ])
        let pivot = PivotTable(name: "Summary", sourceSheetName: "Data", sourceRange: try CellRange("A1:C5"),
                               targetSheetName: "Report", targetOrigin: try CellAddress("A1"), rowFields: ["Place"],
                               columnFields: ["Year"], valueFields: [.init(sourceColumn: "Cost")])
        var book = Workbook(sheets: [data], pivotTables: [pivot])
        try book.refreshPivotTables()
        return book
    }

    @Test func refreshKeepsSavedLayoutAndCache() throws {
        var book = try pivotBook()
        book.sheets[1]["A1"] = "Custom heading"
        book.sheets[1]["F8"] = "Extra item"
        var package = try OPCPackage(data: book.data())
        var doc = try #require(try package.xmlPart(definition))
        doc.root[attribute: "rowHeaderCaption"] = "Region"
        try package.setXMLPart(definition, contentType: nil, document: doc)
        var opened = try Workbook(data: package.serialize())
        let cells = opened.sheets[1].cells
        try opened.refreshPivotTables()
        #expect(opened.sheets[1].cells == cells)
        let saved = try OPCPackage(data: opened.data())
        for part in [definition, cache, "/xl/pivotCache/pivotCacheRecords1.xml"] {
            let data = try #require(package.partData(part))
            #expect(saved.partData(part) == data)
        }
    }

    @Test func anEmptyImportedPivotCanOccupyASingleCell() throws {
        var book = try pivotBook()
        book.sheets[1].cells.removeAll()
        var package = try OPCPackage(data: book.data())
        var doc = try #require(try package.xmlPart(definition))
        doc.root.children.removeAll {
            if case .element(let node) = $0 { return node.localName == "dataFields" }
            return false
        }
        doc.root.mapElements { if $0.localName == "location" { $0[attribute: "ref"] = "A1" } }
        try package.setXMLPart(definition, contentType: nil, document: doc)
        var opened = try Workbook(data: package.serialize())
        try opened.refreshPivotTables()
        #expect(try OPCPackage(data: opened.data()).partData(definition) == package.partData(definition))
        opened.sheets[0]["C2"] = 11
        #expect(throws: OfficeError.self) { try opened.refreshPivotTables() }
    }

    @Test func hiddenAxisItemsFollowTheirValuesWhenTheCacheChanges() throws {
        var package = try OPCPackage(data: pivotBook().data())
        let xml = String(decoding: try #require(package.partData(definition)), as: UTF8.self)
            .replacingOccurrences(of: "<item x=\"1\"/>", with: "<item h=\"1\" x=\"1\"/>")
        package.setBinaryPart(definition, data: Data(xml.utf8))
        var book = try Workbook(data: package.serialize())
        book.sheets[1]["F6"] = "Outside"
        book.sheets[0]["A2"] = "New"
        try book.refreshPivotTables()
        let report = book.sheets[1]
        #expect(report["D5"]?.value == .number(9))
        #expect(report["E6"] == nil)
        #expect(report["F6"]?.value == .text("Outside"))
        #expect(report.cells.values.contains { $0.value == .text("New") })
        #expect(!report.cells.values.contains { $0.value == .text("Hidden") })
        var reopened = try Workbook(data: book.data())
        reopened.sheets[0]["A3"] = "HIDDEN"
        reopened.sheets[0]["C3"] = 100
        try reopened.refreshPivotTables()
        #expect(reopened.sheets[1]["D5"]?.value == .number(9))
        reopened.sheets[0]["A5"] = "New"
        reopened.sheets[0]["B5"] = 2024
        try reopened.refreshPivotTables()
        #expect(reopened.sheets[1]["D5"] == nil)
        #expect(reopened.sheets[1]["C4"]?.value == .number(9))
    }

    @Test func datePageSelectionSurvivesCacheRefresh() throws {
        var book = try pivotBook()
        let first = Date(timeIntervalSince1970: 1_704_067_200)
        for row in 2...5 { book.sheets[0]["B\(row)"] = Cell(.date(first.addingTimeInterval(row == 2 ? 0 : 86400))) }
        book.pivotTables[0].columnFields = []
        let token = try book.displayText(onSheetNamed: "Data", at: "B2")
        book.pivotTables[0].filterFields = [.init(sourceColumn: "Year", selectedValues: [token])]
        try book.refreshPivotTables()
        var opened = try Workbook(data: book.data())
        opened.sheets[0]["C2"] = 40
        try opened.refreshPivotTables()
        #expect(opened.sheets[1]["B3"]?.value == .number(40))
    }

    @Test func removingHostRetiresOnlyUnusedPivotCaches() throws {
        var book = try pivotBook()
        var single = try Workbook(data: book.data())
        single.sheets.removeLast()
        let empty = try OPCPackage(data: single.data())
        #expect(!empty.partPaths.contains { $0.hasPrefix("/xl/pivot") })
        #expect(try empty.xmlPart("/xl/workbook.xml")?.root.firstChild(localName: "pivotCaches") == nil)
        #expect(!empty.relationships(for: "/xl/workbook.xml").contains { $0.type.hasSuffix("/pivotCacheDefinition") })

        var second = book.pivotTables[0]
        second.name = "Other"
        second.targetSheetName = "Other"
        book.pivotTables.append(second)
        try book.refreshPivotTables()
        var package = try OPCPackage(data: book.data())
        let other = "/xl/pivotTables/pivotTable2.xml"
        package.relationshipsByPart[other]?[0].target = "../pivotCache/pivotCacheDefinition1.xml"
        var doc = try #require(try package.xmlPart(other))
        doc.root[attribute: "cacheId"] = try package.xmlPart(definition)?.root[attribute: "cacheId"]
        try package.setXMLPart(other, contentType: nil, document: doc)
        var opened = try Workbook(data: package.serialize())
        opened.sheets.remove(at: 1)
        let one = try OPCPackage(data: opened.data())
        #expect(!one.hasPart(definition) && one.hasPart(other) && one.hasPart(cache))
        opened.sheets.remove(at: 1)
        let none = try OPCPackage(data: opened.data())
        #expect(!none.hasPart(other) && !none.hasPart(cache))
        #expect(!none.hasPart("/xl/pivotCache/pivotCacheRecords1.xml"))
    }

    @Test(arguments: [false, true])
    func copyingTimeAndCalendarCellsAcrossEpochs(from1904: Bool) throws {
        let formats = ["[h]:mm:ss", "hh:mm", "mm:ss.0", "[s]", "[<2]hh:mm;yyyy-mm-dd", "yyyy-mm-dd hh:mm"]
        var sheet = Worksheet(name: "Source")
        for (index, format) in formats.enumerated() {
            sheet["A\(index + 1)"] = Cell(.number(index == 5 ? 45000 : 1.125), style: CellStyle(numberFormat: format))
        }
        sheet["A7"] = Cell(.number(45000), style: CellStyle(numberFormat: formats[4]))
        let bytes = try Workbook(sheets: [sheet], uses1904DateSystem: from1904).data()
        let source = try Workbook(data: bytes)
        let stream = try StreamingXLSXReader(data: bytes).rows(ofSheetAt: 0)
        for index in 1...7 {
            let row = try #require(try stream.nextRow())
            #expect(row.value(atColumn: 1) == source.sheets[0]["A\(index)"]?.value)
        }
        var target = Workbook(sheets: [Worksheet(name: "Cells"), source.sheets[0]], uses1904DateSystem: !from1904)
        for (address, cell) in source.sheets[0].cells { target.sheets[0][address] = cell }
        let package = try OPCPackage(data: target.data())
        for index in 1...2 {
            let root = try #require(try package.xmlPart("/xl/worksheets/sheet\(index).xml")?.root)
            let rows = try #require(root.firstChild(localName: "sheetData")).elementChildren
            let serials = rows.compactMap { $0.firstChild(localName: "c")?.firstChild(localName: "v")?.textContent }.compactMap(Double.init)
            let date = from1904 ? 46462.0 : 43538.0
            #expect(serials == [1.125, 1.125, 1.125, 1.125, 1.125, date, date])
        }
    }

    @Test func addingANoteKeepsRichRunsAndBox() throws {
        var sheet = Worksheet(name: "Notes")
        sheet.comments[try CellAddress("B2")] = CellComment(author: "First", text: "Before")
        var package = try OPCPackage(data: Workbook(sheets: [sheet]).data())
        let notes = "/xl/comments1.xml", vml = "/xl/drawings/vmlDrawing1.vml"
        let xml = String(decoding: try #require(package.partData(notes)), as: UTF8.self)
            .replacingOccurrences(of: "<t>Before</t>", with: "<r><rPr><b/></rPr><t>Before</t></r>")
        let boxes = String(decoding: try #require(package.partData(vml)), as: UTF8.self)
            .replacingOccurrences(of: "width:108pt", with: "width:250pt")
        package.setBinaryPart(notes, data: Data(xml.utf8))
        package.setBinaryPart(vml, data: Data(boxes.utf8))
        var opened = try Workbook(data: package.serialize())
        opened.sheets[0].comments[try CellAddress("A1")] = CellComment(author: "Next", text: "After")
        let saved = try OPCPackage(data: opened.data())
        for (path, tag, node) in [(notes, "commentList", "comment"), (vml, "xml", "shape")] {
            func originalNode(_ source: OPCPackage) throws -> SwiftOfficeCore.XMLElement {
                let root = try #require(try source.xmlPart(path)?.root)
                return try #require((root.firstChild(localName: tag) ?? root).firstChild(localName: node))
            }
            #expect(try originalNode(saved) == originalNode(package))
        }
        #expect(try Workbook(data: saved.serialize()).sheets[0].comments == opened.sheets[0].comments)
    }
}
