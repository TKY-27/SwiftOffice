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

    @Test func numericBooleanSpellings() throws {
        let input = try ods(table("""
        <table:table-row>
          <table:table-cell office:value-type="boolean" office:boolean-value="1"/>
          <table:table-cell office:value-type="boolean" office:boolean-value="0"/>
        </table:table-row>
        """))
        let sheet = try #require(try workbook(input).sheets.first)
        #expect(sheet["A1"]?.value == .boolean(true))
        #expect(sheet["B1"]?.value == .boolean(false))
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
        ("number", "", "<number:fraction number:min-numerator-digits=\"1\" number:min-denominator-digits=\"1\"/>", "?/?")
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

    /// These are written as LibreOffice writes them, and come back as they were.
    @Test(arguments: [
        ("d/m/yyyy",
         "<number:day/><number:text>/</number:text><number:month/><number:text>/</number:text><number:year number:style=\"long\"/>"),
        ("dddd, mmmm dd yy", "<number:day-of-week number:style=\"long\"/><number:text>, </number:text><number:month number:style=\"long\""
            + " number:textual=\"true\"/><number:text> </number:text>"
            + "<number:day number:style=\"long\"/><number:text> </number:text><number:year/>"),
        ("[$-407]d. mmm", "number:country=\"DE\" number:language=\"de\""),
        ("[$-411]ggge\"年 \"m\"月 \"d\"日 \"aaa", "<number:year number:calendar=\"gengou\"/>"),
        ("[$-404]e/m/d", "<number:year number:calendar=\"ROC\"/>"), ("m/d/yy", "number:automatic-order=\"true\""),
        ("m/d/yy h:mm", "number:automatic-order=\"true\""), ("[$-F800]dddd, mmmm d, yyyy", "number:format-source=\"language\""),
        ("yyyy-mm-dd hh:mm:ss.000", "<number:seconds number:style=\"long\" number:decimal-places=\"3\"/>"),
        ("h:mm AM/PM", "<number:time-style"), ("[h]:mm:ss", "number:truncate-on-overflow=\"false\""), ("[mm]:ss", "truncate-on-overflow"),
        ("[ss].00", "truncate-on-overflow"), ("mm:ss.0", "<number:minutes number:style=\"long\"/>"), ("[Red]d/m;@", "fo:color=\"#ff0000\""),
        ("[<40000]d/m/yyyy;yyyy", "value()&lt;40000"), ("ddd", "<number:day-of-week/>"), ("h\"h \"m\"min\"", "<number:minutes/>"),
        ("# ?/?",
         "<number:fraction number:max-denominator-value=\"9\" number:min-denominator-digits=\"1\" number:min-integer-digits=\"0\""),
        ("?/???", "number:min-denominator-digits=\"3\" number:min-numerator-digits=\"1\"/>"), ("0 ??/16", "number:denominator-value=\"16\"")
    ])
    func datesTimesAndFractionsKeepTheirLook(format: String, element: String) throws {
        let sheet = Worksheet(name: "S", rows: [[Cell(.number(45_360.5678), style: CellStyle(numberFormat: format))]])
        let book = Workbook(sheets: [sheet])
        #expect(try content(book).contains(element))
        let back = try workbook(OfficeDocument(book).convertData(to: .ods)).sheets[0]["A1"]?.style.numberFormat
        #expect(back == format.replacingOccurrences(of: ";@", with: ""))
    }

    /// Days before March 1900 have other numbers in OpenDocument, so a time that is written as a date gets 24 hours more. More
    /// than 24 days have too many milliseconds for 32 bits.
    @Test(arguments: [
        (1.4065, "[h]:mm:ss", "PT33H45M21.6S"), (0.75, "h:mm", "PT18H0M0S"), (33.5, "[h]:mm", "PT804H0M0S"),
        (45_360.5678, "h:mm AM/PM", "PT1088653H37M37.92S"), (-1.25, "[h]:mm", "-PT30H0M0S"), (0, "h:mm", "PT0H0M0S"),
        (59.999, "[mm]:ss", "PT1439H58M33.6S"), (0.25, "[Red]h:mm;@", "PT6H0M0S")
    ])
    func timesKeepTheirValueAndFormat(days: Double, format: String, expected: String) throws {
        let sheet = Worksheet(name: "S", rows: [[Cell(.number(days), style: CellStyle(numberFormat: format))]])
        let book = try Workbook(data: Workbook(sheets: [sheet]).data())
        #expect(try content(book).contains("office:time-value=\"\(expected)\""))
        let back = try workbook(OfficeDocument(book).convertData(to: .ods)).sheets[0]["A1"]
        #expect(back?.value == book.sheets[0]["A1"]?.value)
        #expect(back?.style.numberFormat == format.replacingOccurrences(of: ";@", with: ""))
    }

    @Test func everyNumberSurvivesAsADuration() throws {
        var values = [0, 1, 1e-9, 1e-300, 0.1, 1.0 / 3, 2.0 / 86_400, 1e6 + 1.0 / 7, 24.855, 59.999_999_999, 0.1.nextUp, 0.1.nextDown,
                      0.000_115_740_740_740_740_73]
        for step in 1...2_000 { values.append(Double(step) * 0.123_456_789_012_345) }
        for value in values + values.map({ -$0 }) {
            let text = try #require(ODFNumberFormats.duration(days: value))
            #expect(text.allSatisfy { "-PTHMS.0123456789".contains($0) })
            let read = try #require(ODFNumberFormats.days(in: text))
            // Less than a femtosecond has no digits here.
            #expect(read == value || abs(value) < 1e-8 && abs(read - value) < 1e-19, "\(value) as \(text)")
        }
        #expect(ODFNumberFormats.duration(days: 1e300) == nil && ODFNumberFormats.duration(days: .infinity) == nil)
    }

    /// What Excel cannot show is a plain date or time, as before. So is a minute that Excel would take for a month.
    @Test(arguments: [
        ("date", "", "<number:quarter/><number:text> </number:text><number:year/>", "yyyy-mm-dd"),
        ("date", "", "<number:week-of-year/>", "yyyy-mm-dd"),
        ("date", "", "<number:year number:calendar=\"buddhist\"/>", "yyyy-mm-dd"), ("time", "", "<number:minutes/>", "hh:mm:ss"),
        ("date", "", "<number:hours/><number:text> </number:text><number:month/>", "yyyy-mm-dd"),
        ("date", " number:language=\"fr\" number:country=\"FR\"", "<number:day/><number:text> </number:text>"
            + "<number:month number:textual=\"true\" number:possessive-form=\"true\"/>", "[$-40C]d mmm"),
        ("date", " number:automatic-order=\"true\"", "<number:month/><number:text>/</number:text><number:day/>", "m/d"),
        ("time", "",
         "<number:hours/><number:text>:</number:text><number:minutes number:style=\"long\"/><number:text> </number:text><number:am-pm/>",
         "h:mm AM/PM"),
        ("text", "",
         "<number:text-content/><style:map style:condition=\"value()&lt;=1.7976931348623157E+308\" style:apply-style-name=\"P\"/>",
         "[$€-407]#,##0.00;@")
    ])
    func otherDatesStayPlain(kind: String, attributes: String, body: String, expected: String) throws {
        try formatsAreRead(kind: kind, attributes: attributes, body: body, expected: expected)
    }

    // MARK: Operators between references

    @Test(arguments: [
        ("SUM(A1:B2 B1:C2)", "SUM([.A1:.B2]![.B1:.C2])"), ("SUM((A1,B2))", "SUM(([.A1]~[.B2]))"),
        ("SUM(S!A1:B2 'Other Sheet'!B1:C2)", "SUM([$S.A1:.B2]![$'Other Sheet'.B1:.C2])"), ("SUM(A:B B:C)", "SUM([.A:.B]![.B:.C])"),
        ("SUM(1:2 A:A)", "SUM([.1:.2]![.A:.A])"), ("SUM(Alpha Beta)", "SUM(Alpha!Beta)"),
        ("SUM((A1:B2 B1:C2,C3))", "SUM(([.A1:.B2]![.B1:.C2]~[.C3]))"),
        ("SUM((A1:B2,C3) B1:C3)", "SUM(([.A1:.B2]~[.C3])![.B1:.C3])"),
        ("SUM(OFFSET(A1,0,0,2,2) B1:C2)", "SUM(OFFSET([.A1];0;0;2;2)![.B1:.C2])"),
        ("INDEX((A1:B2,C1:C2),1,1,2)", "INDEX(([.A1:.B2]~[.C1:.C2]);1;1;2)"), ("-A1:B2 B2:C3", "-[.A1:.B2]![.B2:.C3]"),
        // These spaces and signs are no operators.
        ("SUM( A1 , B2 )", "SUM( [.A1] ; [.B2] )"), ("IF(A1 >0, B1 , 1 )", "IF([.A1] >0; [.B1] ; 1 )"), ("A1 + B2", "[.A1] + [.B2]"),
        ("\"a b! ~\"&A1&\" ! \"", "\"a b! ~\"&[.A1]&\" ! \""), ("IF(TRUE,#REF!,1)", "IF(TRUE;#REF!;1)"),
        ("SUM({1,2;3,4})", "SUM({1;2|3;4})")
    ])
    func referenceOperators(excel: String, open: String) throws {
        #expect(OpenFormulaConverter.toOpenFormula(excel, upperNames: ["ALPHA", "BETA"]) == "of:=" + open)
        #expect(OpenFormulaConverter.toExcelFormula("of:=" + open) == excel)
    }

    @Test func operatorsInOtherSpellings() {
        #expect(OpenFormulaConverter.toExcelFormula("of:=SUM([.A1:.B2] ! [.B1:.C2])") == "SUM(A1:B2 B1:C2)")
        #expect(OpenFormulaConverter.toExcelFormula("of:=#ref!+#DIV/0!") == "#REF!+#DIV/0!")
        #expect(OpenFormulaConverter.toExcelFormula("msoxl:=S!A1") == "S!A1")
        #expect(OpenFormulaConverter.toOpenFormula("SUM('a b':'c d'!A1:B2)") == "of:=SUM([$'a b'.A1:$'c d'.B2])")
        #expect(OpenFormulaConverter.toOpenFormula("'no reference' + 1") == "of:='no reference' + 1")
        // In a name, a comma joins references without parentheses.
        #expect(OpenFormulaConverter.toOpenFormula("$A$1,$C$3") == "of:=[.$A$1]~[.$C$3]")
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
        do {
            _ = try OfficeDocument(data: data)
            Issue.record("Expected the OpenOffice.org 1 file to be rejected")
        } catch OfficeError.wrongFileType(let reason) {
            #expect(reason.contains("OpenOffice.org 1"))
        } catch {
            Issue.record("Unexpected error: \(error)")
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
