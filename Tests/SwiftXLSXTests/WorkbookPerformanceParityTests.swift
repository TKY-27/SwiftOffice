import Foundation
import Testing
@testable import SwiftOfficeCore
@testable import SwiftXLSX

@Suite("Workbook fast paths agree with the general codecs")
struct WorkbookPerformanceParityTests {
    private static func read(_ rows: String) throws -> Workbook {
        var source = Worksheet(name: "Data")
        source["A1"] = Cell(.text("shared"), style: CellStyle(isBold: true))
        var package = try OPCPackage(data: Workbook(sheets: [source]).data())
        let ns = SpreadsheetXML.namespace
        let xml = "<worksheet xmlns=\"\(ns)\" xmlns:x=\"\(ns)\"><sheetData>\(rows)</sheetData></worksheet>"
        package.setBinaryPart("/xl/worksheets/sheet1.xml", data: Data(xml.utf8))
        return try Workbook(data: package.serialize())
    }

    // A comment breaks the contiguous tags but has no representation in the parsed tree.
    private static func withComments(_ xml: String) -> String {
        ["v", "t", "f"].reduce(xml) { $0.replacingOccurrences(of: "</\($1)>", with: "<!--split--></\($1)>") }
    }

    @Test func rowsMatchAfterEditing() throws {
        let cells = [
            #"<c t="n" r="A1" s="1"><v> 1.25e2 </v></c>"#,
            #"<c s="0" t="s"><v>0</v></c>"#,
            #"<c t="inlineStr"><is><t> A&amp;B&#13;_x0009_ </t></is></c>"#,
            #"<c t="b"><v>TRUE</v></c>"#, #"<c t="e"><v>#N/A</v></c>"#,
            #"<c t="str"><f>IF(A1&lt;5,"&amp;","")</f><v> 日本語 </v></c>"#,
            #"<c t="d"><v>2025-01-02T12:00:00Z</v></c>"#,
            "<c><v></v></c>", "<c/>", "<c><f>A1+1</f><v>126</v></c>",
            #"<c t="inlineStr"><is><t></t></is></c>"#,
            #"<c t="inlineStr"><is><t xml:space="preserve"> </t></is></c>"#,
            #"<c t="inlineStr"><is><r><t>東</t></r><rPh sb="0" eb="1"><t>ひがし</t></rPh></is></c>"#,
            "<c><v>1<![CDATA[2]]><!--three-->3</v></c>",
            "<x:c><x:v>4</x:v></x:c>", "<c> <v>5</v> <extLst><ext/></extLst></c>"
        ]
        let row = "<row r=\"1\">" + cells.joined(separator: "\n") + "</row>"
        let other = #"<row r="3"><c r="B3"><v>2</v></c><c r="A3"><v>1</v></c></row>"#
        for rows in [row + other, other + row, row + #"<row r="1"><c r="Z1"><v>6</v></c></row>"#] {
            var fast = try Self.read(rows)
            var general = try Self.read(Self.withComments(rows))
            #expect(fast == general)
            #expect(fast.sheets[0]["A1"]?.value == .number(125))
            fast.sheets[0]["A5"] = "edit"
            general.sheets[0]["A5"] = "edit"
            #expect(try fast.data() == general.data())
        }
    }

    @Test func malformedCellsAndReferencesMatch() throws {
        let cells = [
            #"<c r="B2"><v>1</v></c>"#, #"<c r="ZZZ"><v>1</v></c>"#,
            #"<c r="A1"><v>1</v></c><c r="A1"><v>2</v></c>"#,
            #"<c s="100"><v>1</v></c>"#, #"<c t="s"><v>9</v></c>"#,
            #"<c t="b"><v>3</v></c>"#, "<c><v>NaN</v></c>", "<c><v>&bogus;</v></c>",
            "<c><v>1]]></v></c>"
        ]
        for cell in cells {
            let rows = "<row>\(cell)</row>"
            let fast = Result { try Self.read(rows) }
            let general = Result { try Self.read(Self.withComments(rows)) }
            guard case .failure(let lhs) = fast, case .failure(let rhs) = general else {
                Issue.record("Expected both readers to reject \(cell)")
                continue
            }
            #expect(String(reflecting: lhs) == String(reflecting: rhs))
        }
    }

    @Test func streamingDescendantsStillDeliversEachValue() throws {
        let xml = "<row><c><v>42</v></c></row>"
        var values: [String] = []
        _ = try XMLTreeParser.parse(
            Data(xml.utf8), partName: "sheet", limits: .standard, streaming: "v", in: ["row", "c"]
        ) { element in values.append(element.textContent) }
        #expect(values == ["42"])
    }

    @Test func contiguousCellsChargeEveryNodeAndLevel() throws {
        for cell in ["<c><f>1</f><v>1</v></c>", "<c><is><t>x</t></is></c>"] {
            let xml = "<row>" + cell + "</row>"
            for input in [xml, Self.withComments(xml)] {
                #expect(throws: OfficeError.limitExceeded("XML node count (4) exceeds maximum limit of 3")) {
                    try XMLTreeParser.parse(input, limits: SecurityLimits(maxXMLNodeCount: 3))
                }
                let depth = cell.contains("<is>") ? 4 : 3
                #expect(throws: OfficeError.limitExceeded("XML nesting depth (\(depth)) exceeds maximum limit of \(depth - 1)")) {
                    try XMLTreeParser.parse(input, limits: SecurityLimits(maxXMLDepth: depth - 1))
                }
                _ = try XMLTreeParser.parse(input, limits: SecurityLimits(maxXMLDepth: depth, maxXMLNodeCount: 4))
            }
        }
    }

    @Test func freshCellsMatchFullSerialization() throws {
        let samples: [Cell] = [
            0, -1, 0.125, Cell(.number(1e-20)), Cell(.number(Double.greatestFiniteMagnitude)),
            "repeat", "repeat", " _x0041_\r\t&<", "日本語", "", true, Cell(.blank), Cell(.error(.ref)),
            Cell(.number(4), formula: "2+2"), Cell(.text("漢字"), phoneticText: "かんじ")
        ]
        var fast = Worksheet(name: "S", rows: [samples])
        fast.hiddenRows = [1, 2]
        fast.rowHeights = [1: 18, 3: 12]
        var general = fast
        for address in fast.cells.keys {
            // A distinct, equal style box takes the ordinary style and XML writer path.
            general.cells[address]?.style.isBold = false
        }
        #expect(fast == general)
        #expect(try Workbook(sheets: [fast]).data() == Workbook(sheets: [general]).data())
    }

    @Test func shortNumbersKeepGeneralRoundingBoundaries() {
        let cases: [(Double, String)] = [
            (-0.0, "0"), (-0.0001, "-0.0001"), (0.000123456, "0.000123456"), (0.0001234567, "0.000123457"),
            (1.234567891, "1.234567891"), (1.2345678916, "1.234567892"), (9_999_999_999, "9999999999"),
            (9_999_999_999.5, "10000000000"), (10_000_000_000, "10000000000")
        ]
        for (value, expected) in cases {
            #expect(SpreadsheetFormat.formatGeneralNumber(value) == expected)
        }
    }

    @Test func unquotedCSVMatchesQuotedFields() throws {
        for infer in [true, false] {
            for separator: Character in [",", "\t", "|"] {
                let options = DelimitedTextOptions(separator: separator, infersTypes: infer)
                for end in ["", "\n", "\r", "\r\n"] {
                    let fields = ["first", "", "字", "á", "-1.5", "FALSE", "#N/A", "2024-01-01", ""]
                    let row = fields.joined(separator: String(separator))
                    let quoted = fields.map { "\"\($0)\"" }.joined(separator: String(separator))
                    let plain = try Workbook(csv: "\u{FEFF}" + row + "\r\n\n" + row + end, options: options)
                    let reference = try Workbook(csv: "\u{FEFF}" + quoted + "\r\n\n" + quoted + end, options: options)
                    #expect(plain == reference)
                    #expect(try plain.data() == reference.data())
                }
            }
        }
    }
}
