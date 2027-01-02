import Foundation
import Testing
@testable import SwiftOfficeCore
@testable import SwiftOfficeRender
@testable import SwiftXLSX

/// What a save keeps from the source file, and what it must not bring back.
@Suite("Workbook preservation")
struct WorkbookPreservationTests {
    private static let main = SpreadsheetXML.namespace
    private static let sheetPath = "/xl/worksheets/sheet1.xml"

    /// A one-sheet workbook with one part replaced.
    private static func workbook(_ sheet: Worksheet, replacing path: String, _ type: String, with xml: String) throws -> Data {
        var package = try OPCPackage(data: Workbook(sheets: [sheet]).data())
        package.setBinaryPart(path, contentType: SpreadsheetXML.content + type + "+xml", data: Data(xml.utf8))
        return try package.serialize()
    }

    // MARK: Untouched and edited workbooks

    @Test("Saving an untouched workbook keeps every part, and any edit still takes effect")
    func untouchedWorkbookKeepsItsParts() throws {
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("SwiftOfficeTests/Fixtures/ms_excel_mac.xlsx")
        let bytes = try Data(contentsOf: fixture)
        let source = try OPCPackage(data: bytes)
        let untouched = try OPCPackage(data: Workbook(data: bytes).data())
        #expect(untouched.partPaths.sorted() == source.partPaths.sorted())
        for path in source.partPaths { #expect(untouched.partData(path) == source.partData(path), "\(path)") }

        func edited(_ change: (inout Workbook) -> Void) throws -> Workbook {
            var book = try Workbook(data: bytes)
            change(&book)
            return try Workbook(data: book.data())
        }
        #expect(try edited { $0.sheets[0]["A1"] = "edited" }.sheets[0]["A1"]?.value == .text("edited"))
        #expect(try edited { $0.sheets[0].name = "Renamed" }.sheets[0].name == "Renamed")
        #expect(try edited { $0.definedNames["New"] = "1" }.definedNames["New"] == "1")
        #expect(try edited { $0.properties.title = "New title" }.properties.title == "New title")
    }

    @Test("Turning an array formula into an ordinary one is saved although the text and value are the same")
    func removedArrayFormulaStaysRemoved() throws {
        let xml = "<worksheet xmlns=\"\(Self.main)\"><sheetData><row r=\"1\"><c r=\"A1\"><f t=\"array\" ref=\"A1:A2\">B1:B2*3</f>"
            + "<v>3</v></c></row><row r=\"2\"><c r=\"A2\"><v>6</v></c></row></sheetData></worksheet>"
        var book = try Workbook(data: Self.workbook(Worksheet(name: "S"), replacing: Self.sheetPath, "worksheet", with: xml))
        let old = try #require(book.sheets[0]["A1"])
        book.sheets[0]["A1"] = Cell(old.value, style: old.style, formula: old.formula)
        let saved = try #require(try OPCPackage(data: book.data()).partData(Self.sheetPath))
        // It is a dynamic array now, which finds out itself how many cells it fills.
        let text = String(decoding: saved, as: UTF8.self)
        #expect(!text.contains("<f t=\"array\" ref=\"A1:A2\"") && text.contains("cm=\"1\""))
    }

    @Test("A chart that replaces an equal one does not bring the old part back")
    func replacedChartIsWritten() throws {
        let chart = OfficeChart(.columnClustered, categories: ["a"], series: [ChartSeries(name: "s", values: [1])])
        let anchor = try CellAddress("C3")
        var authored = Workbook(sheets: [Worksheet(name: "S", rows: [["a", 1]])])
        authored.sheets[0].addChart(chart, at: anchor, size: OfficeSize(width: .pt(200), height: .pt(100)))
        var package = try OPCPackage(data: authored.data())
        let path = try #require(package.partPaths.first { $0.hasPrefix("/xl/charts/chart") })
        let marked = String(decoding: try #require(package.partData(path)), as: UTF8.self)
            .replacingOccurrences(of: "<c:chart>", with: "<!--old--><c:chart>")
        try #require(marked.contains("<!--old-->"))
        package.setBinaryPart(path, data: Data(marked.utf8))

        var book = try Workbook(data: package.serialize())
        let imported = try #require(book.sheets[0].drawings.first)
        guard case .chart(let same) = imported.content else { Issue.record("expected a chart"); return }
        book.sheets[0].drawings = []
        book.sheets[0].addChart(
            same, at: imported.from, offset: imported.fromOffset, size: try #require(imported.size),
            name: imported.name, altText: imported.altText
        )
        let saved = try OPCPackage(data: book.data())
        for path in saved.partPaths where path.hasPrefix("/xl/charts/") {
            #expect(!String(decoding: saved.partData(path) ?? Data(), as: UTF8.self).contains("<!--old-->"))
        }
    }

    // MARK: Namespaces

    /// Every element as `{namespace}name`, with `?` for a prefix that nothing declares.
    private static func resolvedNames(_ element: SwiftOfficeCore.XMLElement, _ outer: [String: String] = [:]) -> [String] {
        var scope = outer
        for attribute in element.attributes where attribute.isNamespaceDeclaration {
            scope[attribute.prefix == nil ? "" : attribute.localName] = attribute.value
        }
        let namespace = scope[element.prefix ?? ""] ?? (element.prefix == nil ? "" : "?")
        return ["{\(namespace == main ? "main" : namespace)}\(element.localName)"]
            + element.elementChildren.flatMap { resolvedNames($0, scope) }
    }

    @Test("Shared strings keep their namespaces in a new root", arguments: [
        ("<x:sst xmlns:x=\"M\"><x:si><x:r><x:rPr><x:b/></x:rPr><x:t>ok</x:t></x:r></x:si></x:sst>", ["si", "r", "rPr", "b", "t"]),
        ("<sst xmlns=\"M\" xmlns:x=\"M\"><si><x:t>ok</x:t></si></sst>", ["si", "t"]),
        ("<x:sst xmlns:x=\"M\" xmlns:y=\"M\"><x:si><y:t>ok</y:t></x:si></x:sst>", ["si", "t"]),
        ("<sst xmlns=\"M\"><si><x:r xmlns=\"\" xmlns:x=\"M\"><x:t>ok</x:t></x:r></si></sst>", ["si", "r", "t"])
    ])
    func sharedStringNamespaces(xml: String, names: [String]) throws {
        let bytes = try Self.workbook(
            Worksheet(name: "S", rows: [["a"]]), replacing: "/xl/sharedStrings.xml", "sharedStrings",
            with: xml.replacingOccurrences(of: "\"M\"", with: "\"\(Self.main)\"")
        )
        var book = try Workbook(data: bytes)
        #expect(book.sheets[0]["A1"]?.value == .text("ok"))
        book.sheets[0]["B1"] = "new"
        let saved = try #require(try OPCPackage(data: book.data()).xmlPart("/xl/sharedStrings.xml")).root
        #expect(Self.resolvedNames(saved) == (["sst"] + names + ["si", "t"]).map { "{main}\($0)" })
    }

    @Test("A foreign element inside a shared string keeps the prefix that only the old root declared")
    func foreignPrefixInSharedString() throws {
        let xml = "<sst xmlns=\"\(Self.main)\" xmlns:e=\"urn:ext\"><si><t>ok</t><e:note/></si></sst>"
        var book = try Workbook(data: Self.workbook(
            Worksheet(name: "S", rows: [["a"]]), replacing: "/xl/sharedStrings.xml", "sharedStrings", with: xml
        ))
        book.sheets[0]["B1"] = "new"
        let saved = try #require(try OPCPackage(data: book.data()).xmlPart("/xl/sharedStrings.xml")).root
        #expect(!Self.resolvedNames(saved).contains { $0.hasPrefix("{?}") })
    }

    @Test("Rich text stored in a prefixed cell keeps its namespace when it moves to the shared strings", arguments: [
        ("xmlns:x=\"M\"", "", "", ""), ("xmlns=\"urn:unused\" xmlns:x=\"M\"", "", "", ""),
        ("xmlns:x=\"M\" xmlns:y=\"urn:other\"", "xmlns:y=\"M\"", "", "y:"), ("xmlns:x=\"M\"", "", "xmlns:z=\"M\"", "z:")
    ])
    func prefixedInlineRichText(root: String, row: String, cell: String, prefix: String) throws {
        let run = prefix.isEmpty ? "x:" : prefix
        let text = "<\(run)r><\(run)rPr><\(run)b/></\(run)rPr><\(run)t>ok</\(run)t></\(run)r>"
        let xml = "<x:worksheet \(root)><x:sheetData><x:row \(row) r=\"1\"><x:c \(cell) r=\"A1\" t=\"inlineStr\"><x:is>\(text)</x:is>"
            .appending("</x:c></x:row></x:sheetData></x:worksheet>").replacingOccurrences(of: "\"M\"", with: "\"\(Self.main)\"")
        var book = try Workbook(data: Self.workbook(Worksheet(name: "S"), replacing: Self.sheetPath, "worksheet", with: xml))
        book.sheets[0]["A2"] = book.sheets[0]["A1"]
        let saved = try #require(try OPCPackage(data: book.data()).xmlPart("/xl/sharedStrings.xml")).root
        #expect(Self.resolvedNames(saved) == ["sst", "si", "r", "rPr", "b", "t"].map { "{main}\($0)" })
    }

    @Test("Styles written with a prefix stay in the SpreadsheetML namespace after an edit")
    func prefixedStyles() throws {
        let xml = "<x:styleSheet xmlns:x=\"\(Self.main)\"><x:fonts><x:font><x:sz val=\"11\"/><x:name val=\"Arial\"/></x:font></x:fonts>"
            + "<x:cellXfs><x:xf fontId=\"0\"/></x:cellXfs></x:styleSheet>"
        var book = try Workbook(data: Self.workbook(
            Worksheet(name: "S", rows: [["a"]]), replacing: "/xl/styles.xml", "styles", with: xml
        ))
        #expect(book.sheets[0]["A1"]?.style.fontName == "Arial")
        var style = CellStyle()
        style.isBold = true
        book.sheets[0]["B1"] = Cell(.text("new"), style: style)
        let saved = try #require(try OPCPackage(data: book.data()).xmlPart("/xl/styles.xml")).root
        #expect(Self.resolvedNames(saved).allSatisfy { $0.hasPrefix("{main}") })
        #expect(saved.firstChild(localName: "fonts")?.elementChildren.count == 2)
    }
}
