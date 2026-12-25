import Foundation
import SwiftDOCX
@testable import SwiftOffice
import SwiftOfficeCore
import SwiftXLSX
import Testing

/// What spreadsheets have to keep on the way from and to OpenDocument. The expected XML is what LibreOffice 25.2 writes.
@Suite("Spreadsheets in OpenDocument")
struct OpenDocumentSheetTests {
    /// A file with these tables and automatic styles, in the words of LibreOffice.
    private func ods(_ tables: String, styles: String = "", mimetype: String? = nil) throws -> Data {
        var archive = try ZIPArchive(data: OfficeDocument(Workbook(sheets: [Worksheet(name: "S")])).convertData(to: .ods))
        let index = try #require(archive.entries.firstIndex { $0.path == "content.xml" })
        let xml = String(decoding: archive.entries[index].data, as: UTF8.self)
        let start = try #require(xml.range(of: "<table:table ")), end = try #require(xml.range(of: "</table:table>"))
        let content = xml.replacingCharacters(in: start.lowerBound..<end.upperBound, with: tables)
            .replacingOccurrences(
                of: "<office:automatic-styles[^>]*/>|<office:automatic-styles>.*?</office:automatic-styles>",
                with: "<office:automatic-styles>\(NSRegularExpression.escapedTemplate(for: styles))</office:automatic-styles>",
                options: .regularExpression
            )
        archive.entries[index] = ZIPEntry(path: "content.xml", data: Data(content.utf8))
        if let mimetype, let type = archive.entries.firstIndex(where: { $0.path == "mimetype" }) {
            archive.entries[type] = ZIPEntry(path: "mimetype", data: Data(mimetype.utf8), compress: false)
            archive.entries.removeAll { $0.path == "META-INF/manifest.xml" }
        }
        return try archive.serialize()
    }

    private func table(_ rows: String, name: String = "S") -> String { "<table:table table:name=\"\(name)\">\(rows)</table:table>" }

    /// The workbook after it was written as `.xlsx` and opened again.
    private func workbook(_ data: Data) throws -> Workbook {
        try Workbook(data: OfficeDocument(data: data).convertData(to: .xlsx))
    }

    private func content(_ workbook: Workbook) throws -> String {
        let archive = try ZIPArchive(data: OfficeDocument(workbook).convertData(to: .ods))
        return String(decoding: try #require(archive.entries.first { $0.path == "content.xml" }).data, as: UTF8.self)
    }

    // MARK: Errors

    @Test(arguments: [
        ("#WERT!", ExcelError.value), ("#NV", .na), ("#¡DIV/0!", .div0), ("#NOM?", .name), ("#ЧИСЛО!", .num), ("Err:502", .value),
        ("Chyba:503", .num), ("Err:532", .div0), ("#N/A", .na), ("#ANYTHING!", .value), ("", .value)
    ])
    func errorsInAnyLanguageStayErrors(shown: String, expected: ExcelError) throws {
        let error = "office:value-type=\"string\" office:string-value=\"\" calcext:value-type=\"error\"><text:p>\(shown)</text:p>"
        let row = "<table:table-row><table:table-cell table:formula=\"of:=LOG([.B9])\" \(error)</table:table-cell>"
            + "<table:table-cell \(error)</table:table-cell></table:table-row>"
        let sheet = try workbook(ods(table(row))).sheets[0]
        #expect(sheet["A1"]?.value == .error(expected) && sheet["A1"]?.formula == "LOG(B9)")
        #expect(sheet["B1"]?.value == .error(expected))
    }

    /// LibreOffice writes an error that someone typed as a formula, and `#REF!` in small letters.
    @Test(arguments: ["of:=#N/A", "of:#N/A", "of:=#ref!"])
    func typedErrorsAreValues(formula: String) throws {
        let cell = "<table:table-cell table:formula=\"\(formula)\" office:value-type=\"string\" office:string-value=\"\""
            + " calcext:value-type=\"error\"><text:p>#NAME?</text:p></table:table-cell>"
        let sheet = try workbook(ods(table("<table:table-row>\(cell)</table:table-row>"))).sheets[0]
        #expect(sheet["A1"]?.value == .error(formula.contains("ref") ? .ref : .na) && sheet["A1"]?.formula == nil)
    }

    @Test func errorsHaveTheirTypeInOpenDocument() throws {
        var sheet = Worksheet(name: "S")
        sheet["A1"] = Cell(.error(.div0))
        sheet["B1"] = Cell(.error(.na), formula: "NA()")
        sheet["C1"] = Cell(.text("#N/A"))
        let xml = try content(Workbook(sheets: [sheet]))
        #expect(xml.matches(of: /calcext:value-type="error"/).count == 2)
        let result = try workbook(OfficeDocument(Workbook(sheets: [sheet])).convertData(to: .ods)).sheets[0]
        #expect(result["A1"]?.value == .error(.div0) && result["A1"]?.formula == nil)
        #expect(result["B1"]?.value == .error(.na) && result["B1"]?.formula == "NA()")
        #expect(result["C1"]?.value == .text("#N/A"))
    }

    // MARK: Currencies

    private static let digits = "<number:number number:decimal-places=\"2\" number:min-integer-digits=\"1\" number:grouping=\"true\"/>"
    private static let euro = "<number:currency-symbol number:language=\"de\" number:country=\"DE\">€</number:currency-symbol>"

    @Test(arguments: [
        ("currency", "", digits + "<number:text> </number:text>" + euro, "#,##0.00 [$€-407]"),
        // The style can name the country, and the symbol stay empty.
        ("currency", " number:language=\"en\" number:country=\"GB\"", "<number:currency-symbol/>" + digits, "[$£-809]#,##0.00"),
        ("currency", "", "<number:currency-symbol/>" + digits, "[$$]#,##0.00"),
        ("currency", "", "<style:text-properties fo:color=\"#ff0000\"/><number:text>-</number:text>" + euro + digits
            + "<style:map style:condition=\"value()&gt;=0\" style:apply-style-name=\"P\"/>", "[$€-407]#,##0.00;[Red]-[$€-407]#,##0.00"),
        ("number", "", digits + "<number:text> €</number:text>", "#,##0.00\" €\""),
        ("percentage", "", "<number:number number:decimal-places=\"1\" number:min-integer-digits=\"1\"/><number:text>%</number:text>",
         "0.0%"),
        ("number", "", "<number:number number:decimal-places=\"3\" number:min-decimal-places=\"1\" number:min-integer-digits=\"2\"/>"
            + "<style:map style:condition=\"value()&gt;=100\" style:apply-style-name=\"P\"/>", "[>=100][$€-407]#,##0.00;00.0##"),
        ("number", "", "<number:number number:min-integer-digits=\"1\"/>", "General"),
        ("number", "", "<number:fraction number:min-numerator-digits=\"1\" number:min-denominator-digits=\"1\"/>", "0")
    ] as [(String, String, String, String?)])
    func formatsAreRead(kind: String, attributes: String, body: String, expected: String?) throws {
        let styles = "<number:\(kind)-style style:name=\"N\"\(attributes)>\(body)</number:\(kind)-style>"
            + "<number:currency-style style:name=\"P\" style:volatile=\"true\">\(Self.euro)\(Self.digits)</number:currency-style>"
            + "<style:style style:name=\"ce1\" style:family=\"table-cell\" style:data-style-name=\"N\"/>"
        let cell = "<table:table-cell table:style-name=\"ce1\" office:value-type=\"float\" office:value=\"5\"><text:p>5</text:p>"
        let data = try ods(table("<table:table-row>\(cell)</table:table-cell></table:table-row>"), styles: styles)
        let format = try workbook(data).sheets[0]["A1"]?.style.numberFormat
        #expect(format == expected)
    }

    /// Each format shows the same after a round trip, also where it is written in another way.
    @Test(arguments: [
        "\"$\"#,##0.00", "#,##0.00\\ \"€\"", "[$€-407]#,##0.00", "#,##0.00\\ [$€-407]", "[$$-409]#,##0", "$ #,##0", "#,##0.00 [$USD]",
        "#,##0.00\\ \"€\";[Red]\\-#,##0.00\\ \"€\"", "_(\"$\"* #,##0.00_);_(\"$\"* \\(#,##0.00\\);_(\"$\"* \"-\"??_);_(@_)", "0.0%",
        "[$kr-41D]\\ #,##0.00", "#,##0.0##", "#,##0,,\"M\"", "0.00E+00", "[>=100]0.0;0.000", "000", "\"1;2\"0", "@", "0.00", "#,##0", ";;;"
    ])
    func formatsShowTheSameAfterARoundTrip(format: String) throws {
        let values = [1_234_567.891, -1_234.5, 0, 0.5]
        var sheet = Worksheet(name: "S")
        for (index, value) in values.enumerated() {
            sheet[index + 1, 1] = Cell(.number(value), style: CellStyle(numberFormat: format))
        }
        let result = try workbook(OfficeDocument(Workbook(sheets: [sheet])).convertData(to: .ods)).sheets[0]
        for index in values.indices {
            let place = "A\(index + 1)"
            // Room for a bracket is a space.
            let shown = try sheet.displayText(at: place, uses1904DateSystem: false).filter { $0 != " " }
            let other = try result.displayText(at: place, uses1904DateSystem: false).filter { $0 != " " }
            #expect(other == shown, "\(values[index]) as \(result[index + 1, 1]?.style.numberFormat ?? "")")
        }
    }

    @Test func currenciesNameTheirCountryInOpenDocument() throws {
        let sheet = Worksheet(name: "S", rows: [[Cell(.number(5), style: CellStyle(numberFormat: "#,##0.00 [$€-407]"))]])
        let xml = try content(Workbook(sheets: [sheet]))
        #expect(xml.contains("<number:currency-style") && xml.contains("number:country=\"DE\" number:language=\"de\">€<"))
    }

    // MARK: Links and names

    @Test(arguments: [
        ("S!B2", "#S.B2", "#S!B2"), ("B2", "#S.B2", "#S!B2"), ("'Other Sheet'!$A$1:B2", "#'Other Sheet'.A1:B2", "#'Other Sheet'!A1:B2"),
        ("#Place", "#Place", "#Place"), ("https://example.org/a#b.c1", "https://example.org/a#b.c1", "https://example.org/a#b.c1")
    ])
    func linksInsideTheFileLeadToTheSameCell(target: String, open: String, back: String) throws {
        var sheet = Worksheet(name: "S")
        sheet["A1"] = Cell(.text("Go  there"), hyperlink: target)
        let book = Workbook(sheets: [sheet, Worksheet(name: "Other Sheet")], definedNames: ["Place": "S!$A$1"])
        let xml = try content(book)
        #expect(xml.replacingOccurrences(of: "&apos;", with: "'").contains("xlink:href=\"\(open)\""))
        // LibreOffice shows the address when the words stand in a span.
        #expect(xml.contains(">Go <text:s text:c=\"1\"/>there</text:a>"))
        guard case .spreadsheet(let result) = try OfficeDocument(data: OfficeDocument(book).convertData(to: .ods)) else { return }
        #expect(result.sheets[0]["A1"]?.hyperlink == back && result.sheets[0]["A1"]?.value == .text("Go  there"))
    }

    @Test func longSheetNamesGetShorterWithEverythingThatNamesThem() throws {
        let first = "Utilities (FX Kurse, Kreditkarten etc)", second = "Utilities (FX Kurse, Kreditkarten und mehr)"
        func cell(_ sheet: String) -> String {
            "<table:table-row><table:table-cell table:formula=\"of:=[$'\(sheet)'.A1]\" office:value-type=\"float\" office:value=\"0\">"
                + "<text:p><text:a xlink:href=\"#'\(sheet)'.B2\">0</text:a></text:p></table:table-cell></table:table-row>"
        }
        let names = "<table:named-expressions><table:named-range table:name=\"Spot\" table:base-cell-address=\"$S.$A$1\""
            + " table:cell-range-address=\"$'\(second)'.$A$1\"/></table:named-expressions>"
        let data = try ods(table(cell(first) + cell(second)) + table("", name: first) + table("", name: second) + names)
        let short = ["Utilities (FX Kurse, Kreditkart", "Utilities (FX Kurse, Kreditka_2"]
        let document = try OfficeDocument(data: data)
        #expect(document.importIssues.filter { $0.code == "IMPORT_SHEET_RENAMED" }.count == 2)
        let book = try Workbook(data: document.convertData(to: .xlsx))
        #expect(book.sheets.map(\.name) == ["S"] + short)
        #expect([1, 2].map { book.sheets[0][$0, 1]?.formula } == short.map { "'\($0)'!A1" })
        #expect([1, 2].map { book.sheets[0][$0, 1]?.hyperlink?.replacingOccurrences(of: "#", with: "") } == short.map { "'\($0)'!B2" })
        #expect(book.definedNames["Spot"] == "'\(short[1])'!$A$1")
    }

    // MARK: Repeats and old files

    private static let one = "<table:table-cell office:value-type=\"float\" office:value=\"1\"><text:p>1</text:p></table:table-cell>"

    @Test(arguments: ["16777213", String(Int.max)])
    func emptyCellsMayReachBeyondTheGrid(count: String) throws {
        let blank = "<table:table-cell table:number-columns-repeated=\"\(count)\"/>"
        let rows = "<table:table-column table:number-columns-repeated=\"\(count)\"/><table:table-row>\(Self.one)\(blank)</table:table-row>"
            + "<table:table-row table:number-rows-repeated=\"\(count)\">\(blank)</table:table-row>"
        #expect(try workbook(ods(table(rows))).sheets[0].cells.count == 1)
        // A value behind them has no place in the grid.
        let behind = rows + "<table:table-row>\(Self.one)</table:table-row>"
        #expect(throws: OfficeError.self) { try OfficeDocument(data: ods(table(behind))) }
        let beside = "<table:table-row>\(blank)\(Self.one)</table:table-row>"
        #expect(throws: OfficeError.self) { try OfficeDocument(data: ods(table(beside))) }
        let repeated = "<table:table-row table:number-rows-repeated=\"\(count)\">\(Self.one)</table:table-row>"
        #expect(throws: OfficeError.self) { try OfficeDocument(data: ods(table(repeated))) }
    }

    @Test func filesOfOpenOffice1AreNamed() throws {
        let data = try ods(table(""), mimetype: "application/vnd.sun.xml.calc")
        #expect { try OfficeDocument(data: data) } throws: { error in
            guard case .wrongFileType(let reason) = error as? OfficeError else { return false }
            return reason.contains("OpenOffice.org 1")
        }
    }

    // MARK: Tables in cells

    /// The schema has no place for a table in a paragraph, but such files exist.
    @Test(arguments: [false, true])
    func tablesInCellsComeAlong(isInParagraph: Bool) throws {
        let inner = WordTable(rows: [WordTableRow(cells: [WordTableCell(blocks: [.paragraph(WordParagraph("Inner"))])])])
        let blocks: [WordBlock] = [.paragraph(WordParagraph("Before")), .table(inner), .paragraph(WordParagraph("After"))]
        let outer = WordTable(rows: [WordTableRow(cells: [WordTableCell(blocks: blocks)])])
        var package = try OPCPackage(data: WordDocument(blocks: [.table(outer)]).data())
        if isInParagraph {
            let path = "/word/document.xml"
            var xml = String(decoding: try #require(package.partData(path)), as: UTF8.self)
            let start = try #require(xml.range(of: "Before</w:t></w:r></w:p>")), end = try #require(xml.range(of: "</w:tbl>"))
            xml.insert(contentsOf: "</w:p>", at: end.upperBound)
            xml.replaceSubrange(start, with: "Before</w:t></w:r>")
            package.setBinaryPart(path, data: Data(xml.utf8))
        }
        let document = try OfficeDocument(data: package.serialize())
        guard case .word(let result) = try OfficeDocument(data: document.convertData(to: .odt)),
              case .table(let table)? = result.blocks.first else {
            Issue.record("Expected a table")
            return
        }
        let texts = table.rows[0].cells[0].blocks.map(Self.text)
        #expect(texts.filter { !$0.isEmpty } == ["Before", "[Inner]", "After"])
    }

    private static func text(_ block: WordBlock) -> String {
        switch block {
        case .paragraph(let paragraph): paragraph.plainText
        case .table(let table): "[" + table.rows[0].cells[0].blocks.map(text).joined() + "]"
        default: ""
        }
    }
}
