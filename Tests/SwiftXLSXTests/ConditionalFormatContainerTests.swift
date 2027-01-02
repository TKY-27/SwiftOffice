import Foundation
import SwiftOfficeCore
@testable import SwiftXLSX
import Testing

/// What saving keeps of the elements around conditional formats, and what other parts and workbooks see of them.
@Suite("Conditional formats and the XML around them")
struct ConditionalFormatContainerTests {
    private static let x14 = "http://schemas.microsoft.com/office/spreadsheetml/2009/9/main"
    private static let linkURI = "{B025F937-C7B1-47D3-B67F-A62EFF666E3E}"
    private static let lost = "XLSX_CONDITIONAL_FORMAT_EXTENSION_LOST"

    /// A sheet with 1, 2, 3 in the columns A to C.
    private static func book(_ formats: String, extended: String = "", declaresX14: Bool = true) throws -> Workbook {
        let sheet = Worksheet(name: "Data", rows: [[1, 1, 1], [2, 2, 2], [3, 3, 3]])
        return try edited(Workbook(sheets: [sheet]), "/xl/worksheets/sheet1.xml") { xml in
            let list = """
            <extLst><ext uri="{78C0D931-6437-407d-A8EE-F0AAD7539E65}" xmlns:x14="\(x14)" \
            xmlns:xm="http://schemas.microsoft.com/office/excel/2006/main"><x14:conditionalFormattings>\(extended)\
            </x14:conditionalFormattings></ext></extLst>
            """
            return xml.replacingOccurrences(of: "<worksheet ", with: "<worksheet " + (declaresX14 ? "xmlns:x14=\"\(x14)\" " : ""))
                .replacingOccurrences(of: "</sheetData>", with: "</sheetData>" + formats)
                .replacingOccurrences(of: "</worksheet>", with: (extended.isEmpty ? "" : list) + "</worksheet>")
        }
    }

    private static func edited(_ book: Workbook, _ path: String, _ change: (String) -> String) throws -> Workbook {
        var package = try OPCPackage(data: book.data())
        package.setBinaryPart(path, data: Data(change(try text(of: path, in: package)).utf8))
        return try Workbook(data: package.serialize())
    }

    private static func text(of path: String, in package: OPCPackage) throws -> String {
        String(decoding: try #require(package.partData(path)), as: UTF8.self)
    }

    private static func xml(_ book: Workbook, sheet: Int = 1) throws -> String {
        try text(of: "/xl/worksheets/sheet\(sheet).xml", in: OPCPackage(data: book.data()))
    }

    private static func count(_ part: String, in text: String) -> Int { text.components(separatedBy: part).count - 1 }

    /// A bar for A1:A3 whose link looks like this.
    private static func bar(_ extensions: String, thresholds: String = "<cfvo type=\"min\"/>") -> String {
        """
        <conditionalFormatting sqref="A1:A3"><cfRule type="dataBar" priority="1"><dataBar>\(thresholds)<cfvo type="max"/>\
        <color rgb="FF638EC6"/></dataBar><extLst>\(extensions)</extLst></cfRule></conditionalFormatting>
        """
    }

    /// The addition for the bar `{A}`, which shows it only for values above 1.
    private static func addition(sqref: String = "<xm:sqref>A1:A3</xm:sqref>") -> String {
        """
        <x14:conditionalFormatting><x14:cfRule type="dataBar" activePresent="1" id="{A}"><xm:f>A1&gt;1</xm:f><x14:dataBar>\
        <x14:cfvo type="autoMin"/><x14:cfvo type="autoMax"/></x14:dataBar></x14:cfRule>\(sqref)</x14:conditionalFormatting>
        """
    }

    private static func cellsWithBars(_ book: Workbook) -> [String] {
        ConditionalFormatEvaluator(book, palette: []).looks(ofSheetAt: 0).filter { $0.value.bar != nil }.keys.map(\.description).sorted()
    }

    private static let other = ConditionalFormatRule(
        ranges: [try? CellRange("C1:C3")].compactMap { $0 }, type: .notBlanks, priority: 9
    )

    // MARK: - Prefixes and links

    @Test func linkDeclaresItsPrefix() throws {
        // The worksheet declares x14 here, but a copy of the sheet has a new one.
        var book = try Self.book(Self.bar("<ext uri=\"\(Self.linkURI)\"><x14:id>{A}</x14:id></ext>"), extended: Self.addition())
        book.sheets.append(book.sheets[0])
        book.sheets[1].name = "Copy"
        let link = "<x14:id xmlns:x14=\"\(Self.x14)\">{A}</x14:id>"
        #expect(try Self.xml(book, sheet: 2).contains(link))

        // Here x14 has another prefix, which only the link declares.
        let ext = "<ext uri=\"\(Self.linkURI)\" xmlns:q=\"\(Self.x14)\"><q:id>{A}</q:id></ext>"
        book = try Self.book(Self.bar(ext), extended: Self.addition(), declaresX14: false)
        book.sheets[0].conditionalFormats.append(Self.other)
        #expect(try Self.xml(book).contains(link))
        #expect(try Self.cellsWithBars(Workbook(data: book.data())) == ["A2", "A3"])
    }

    @Test func onlyTheLinkOfExcelConnectsABar() throws {
        let foreign = "<ext uri=\"{F}\"><r:id xmlns:r=\"urn:example:cf\">{A}</r:id></ext>"
        let alone = try Self.book(Self.bar(foreign), extended: Self.addition())
        #expect(Self.cellsWithBars(alone) == ["A1", "A2", "A3"], "this id means something else")

        let link = "<ext uri=\"\(Self.linkURI)\"><x14:id>{A}</x14:id></ext>"
        let second = foreign.replacingOccurrences(of: "{A}", with: "{B}")
        let linked = try Self.book(Self.bar(second + link), extended: Self.addition())
        #expect(Self.cellsWithBars(linked) == ["A2", "A3"])
    }

    @Test func additionWithoutCellsHasThoseOfItsBar() throws {
        let link = "<ext uri=\"\(Self.linkURI)\"><x14:id>{A}</x14:id></ext>"
        var book = try Self.book(Self.bar(link), extended: Self.addition(sqref: ""))
        #expect(Self.cellsWithBars(book) == ["A2", "A3"])
        book.sheets[0].conditionalFormats.append(Self.other)
        #expect(try Self.cellsWithBars(Workbook(data: book.data())) == ["A2", "A3"])
        book.sheets[0].conditionalFormats[0].ranges = [try CellRange("A3:A3")]
        #expect(try Self.xml(book).contains("<xm:sqref>A3</xm:sqref>"))
    }

    @Test func everyCopyOfABarHasItsOwnId() throws {
        let link = "<ext uri=\"\(Self.linkURI)\"><x14:id>{A}</x14:id></ext>"
        var book = try Self.book(Self.bar(link), extended: Self.addition())
        let bar = book.sheets[0].conditionalFormats[0]
        for _ in 1...20 { book.sheets[0].conditionalFormats.append(bar) }
        let ids = try Workbook(data: book.data()).sheets[0].conditionalFormats.compactMap(\.details?.id)
        #expect(ids.count == 21 && Set(ids).count == 21 && ids[0] == "{A}")
        #expect(ids[1] == "{5F0FF1CE-0000-4000-8000-000000000001}" && ids[20] == "{5F0FF1CE-0000-4000-8000-000000000014}")
    }

    // MARK: - Rules in one element

    private static func rule(_ priority: Int) -> String {
        "<cfRule type=\"expression\" priority=\"\(priority)\"><formula>A1=\(priority)</formula></cfRule>"
    }

    private static let group = """
    <conditionalFormatting sqref="A1:A3 C1:C1">\(rule(1))\(rule(2))\(rule(3))\
    <extLst><ext uri="{G}"><g xmlns="urn:example:group"/></ext></extLst></conditionalFormatting>
    """

    @Test func rulesOfOneElementStayInIt() throws {
        var book = try Self.book(Self.group)
        book.sheets[0].conditionalFormats[1].priority = 7
        book.sheets[0].conditionalFormats.append(Self.other)
        #expect(try Self.xml(book).contains(Self.group.replacingOccurrences(of: "priority=\"2\"", with: "priority=\"7\"")))
        #expect(!book.validate().issues.map(\.code).contains(Self.lost))
    }

    private static let separations: [(String, @Sendable (inout [ConditionalFormatRule]) -> Void, [String])] = [
        ("removed", { $0.remove(at: 1) }, ["1 3"]),
        ("moved", { $0[1].ranges = other.ranges }, ["1", "2", "3"]),
        ("another between", { $0.insert(other, at: 1) }, ["1", "9", "2 3"]),
        ("copied", { $0.append($0[0]) }, ["1 2 3 1"])
    ]

    private static let separationNames = separations.map { $0.0 }

    @Test("The extension of rules that were separated is dropped with a warning", arguments: separationNames)
    func separatedRules(how: String) throws {
        let (_, change, expected) = try #require(Self.separations.first { $0.0 == how })
        var book = try Self.book(Self.group)
        #expect(!book.validate().issues.map(\.code).contains(Self.lost))
        change(&book.sheets[0].conditionalFormats)
        let xml = try Self.xml(book)
        let groups = xml.components(separatedBy: "<conditionalFormatting ").dropFirst().map { group in
            group.matches(of: /priority="(\d+)"/).map { String($0.output.1) }.joined(separator: " ")
        }
        #expect(groups == expected && !xml.contains("urn:example:group"))
        #expect(book.validate().issues.map(\.code) == [Self.lost])
        #expect(try Workbook(data: book.data()).validate().issues.isEmpty)
    }

    @Test func longListOfCellsIsWrittenOnce() throws {
        let area = (1...2_000).map { "A\($0 * 2)" }.joined(separator: " ")
        let rules = (1...500).map(Self.rule).joined()
        var book = try Self.book("<conditionalFormatting sqref=\"\(area)\">\(rules)</conditionalFormatting>")
        let size = try Self.xml(book).utf8.count
        book.sheets[0].conditionalFormats[250].priority = 600
        #expect(try Self.xml(book).utf8.count == size)
    }

    // MARK: - Alternatives

    private static let alternatives = """
    <conditionalFormatting sqref="A1:A3"><mc:AlternateContent xmlns:mc="http://schemas.openxmlformats.org/markup-compatibility/2006">\
    <mc:Choice Requires="x14">\(rule(1))</mc:Choice><mc:Fallback>\(rule(5))</mc:Fallback></mc:AlternateContent>\(rule(2))\
    </conditionalFormatting>
    """

    @Test func alternativesStayUntilARuleChanges() throws {
        var book = try Self.book(Self.alternatives)
        #expect(book.sheets[0].conditionalFormats.map(\.priority) == [1, 2])
        book.sheets[0].conditionalFormats.append(Self.other)
        let kept = try Self.xml(book)
        let inside = Self.alternatives.dropFirst("<conditionalFormatting sqref=\"A1:A3\"".count)
        #expect(kept.contains(inside) && !book.validate().issues.map(\.code).contains(Self.lost))
        // `Requires` names a prefix, which a new sheet has to declare as well.
        var copy = book
        copy.sheets.append(copy.sheets[0])
        copy.sheets[1].name = "Copy"
        let element = try #require(Self.xml(copy, sheet: 2).firstMatch(of: /<conditionalFormatting [^>]*>/)).output
        #expect(element.contains("xmlns:x14=\"\(Self.x14)\""))

        book.sheets[0].conditionalFormats[1].priority = 4
        let changed = try Self.xml(book)
        #expect(changed.contains("<conditionalFormatting sqref=\"A1:A3\">\(Self.rule(1))"))
        #expect(!changed.contains("AlternateContent") && book.validate().issues.map(\.code).contains(Self.lost))
        #expect(try Workbook(data: book.data()).sheets[0].conditionalFormats.map(\.priority) == [1, 4, 9])
    }

    // MARK: - Other workbooks and parts

    @Test func extensionsInsideALookStayAtHome() throws {
        let foreign = "<extLst><ext uri=\"{F}\"><r:data xmlns:r=\"urn:example:cf\" r:value=\"private\"/></ext></extLst>"
        let looks = """
        <x14:conditionalFormatting><x14:cfRule type="expression" priority="2" id="{D}"><xm:f>TRUE</xm:f><x14:dxf><font><b val="0"/></font>\
        \(foreign)</x14:dxf></x14:cfRule><xm:sqref>B1:B3</xm:sqref></x14:conditionalFormatting>
        """
        var book = try Self.book(Self.bar(foreign, thresholds: "<cfvo type=\"min\">\(foreign)</cfvo>"), extended: looks)
        let json = try JSONEncoder().encode(book)
        #expect(!String(decoding: json, as: UTF8.self).contains("private"))
        for copy in [Workbook(sheets: book.sheets), try JSONDecoder().decode(Workbook.self, from: json)] {
            let xml = try Self.xml(copy)
            #expect(!xml.contains("private") && Self.count("cfRule ", in: xml) == 2)
        }
        for index in 0...1 { book.sheets[0].conditionalFormats[index].priority += 10 }
        book.sheets[0].conditionalFormats[1].style?.fontColor = "FF0000"
        #expect(try Self.count("private", in: Self.xml(book)) == 3)
    }

    @Test func pivotTablesFollowTheirRules() throws {
        let rules = "<conditionalFormatting pivot=\"1\" sqref=\"A1:A3\">\(Self.rule(1))\(Self.rule(2))</conditionalFormatting>"
        let other = "<conditionalFormatting sqref=\"B1\">\(Self.rule(3))</conditionalFormatting>"
        let path = "/xl/pivotTables/pivotTable1.xml"
        var package = try OPCPackage(data: Self.book(rules + other).data())
        let formats = (1...2).map { "<conditionalFormat priority=\"\($0)\"><pivotAreas count=\"0\"/></conditionalFormat>" }
        let pivot = "<pivotTableDefinition xmlns=\"\(SpreadsheetXML.namespace)\" name=\"P\">"
        package.setBinaryPart(
            path, contentType: SpreadsheetXML.content + "pivotTable+xml",
            data: Data("\(pivot)<conditionalFormats count=\"2\">\(formats.joined())</conditionalFormats></pivotTableDefinition>".utf8)
        )
        _ = package.addRelationship(
            from: "/xl/worksheets/sheet1.xml", type: OPCNamespaces.relationships + "/pivotTable", target: "../pivotTables/pivotTable1.xml"
        )
        let book = try Workbook(data: package.serialize())
        func pivotRules(_ change: (inout [ConditionalFormatRule]) -> Void) throws -> [String] {
            var copy = book
            change(&copy.sheets[0].conditionalFormats)
            let xml = try Self.text(of: path, in: OPCPackage(data: copy.data()))
            return xml.matches(of: /(?:count|priority)="(\d+)"><(?:conditionalFormat|pivotAreas)/).map { String($0.output.1) }
        }
        #expect(try pivotRules { $0[2].priority = 8 } == ["2", "1", "2"])
        #expect(try pivotRules { ($0[0].priority, $0[1].priority) = (2, 1) } == ["2", "2", "1"])
        #expect(try pivotRules { $0.remove(at: 0) } == ["1", "2"])
        #expect(try pivotRules { $0.removeAll() } == [])
    }
}
