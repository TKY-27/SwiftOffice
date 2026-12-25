import Foundation
import SwiftOfficeCore
import SwiftXLSX
import Testing

@Suite struct StreamingResultTests {
    private func fixture(_ rows: String, declaration: String = "") throws -> Data {
        var package = try OPCPackage(data: Workbook().data())
        let xml = """
        \(declaration)<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
        <sheetData>\(rows)</sheetData></worksheet>
        """
        package.setBinaryPart("/xl/worksheets/sheet1.xml", data: Data(xml.utf8))
        return try package.serialize()
    }

    @Test func onlyWorksheetTabsHaveRowIndices() throws {
        let sheets = ["First", "Chart", "Dialog", "Last"].enumerated().map { Worksheet(name: $1, rows: [[Cell(.number(Double($0)))]]) }
        var package = try OPCPackage(data: Workbook(sheets: sheets).data())
        let path = "/xl/workbook.xml"
        for (i, rel) in package.relationships(for: path).enumerated() {
            if rel.target.hasSuffix("sheet2.xml") {
                package.relationshipsByPart[path]?[i].type = OPCNamespaces.relationships + "/chartsheet"
            }
            if rel.target.hasSuffix("sheet3.xml") {
                package.relationshipsByPart[path]?[i].type = OPCNamespaces.relationships + "/dialogsheet"
            }
        }
        let bytes = try package.serialize()
        #expect(try Workbook(data: bytes).sheets.map(\.name) == ["First", "Last"])
        let reader = try StreamingXLSXReader(data: bytes)
        #expect(reader.sheetNames == ["First", "Last"])
        #expect(try reader.rows(ofSheetAt: 1).nextRow()?.value(atColumn: 1) == .number(3))
    }

    @Test func textNodesAndCellOrder() throws {
        let bytes = try fixture("""
        <row r="1"><c r="D1"><f>1<![CDATA[+]]>1</f><v>2</v></c>
        <c r="C1" t="str"><v>a<?skip it?>b</v></c>
        <c r="A1" t="inlineStr"><is><t>&amp;<![CDATA[&amp;</t>]]><!-- skip -->!</t></is></c>
        <c r="B1"><v>4<!-- skip -->2</v></c></row>
        """)
        let expected: [CellValue] = [.text("&&amp;</t>!"), .number(42), .text("ab"), .number(2)]
        let normal = try Workbook(data: bytes).sheets[0]
        #expect(["A1", "B1", "C1", "D1"].compactMap { normal[$0]?.value } == expected)
        let stream = try StreamingXLSXReader(data: bytes).rows()
        let row = try #require(try stream.nextRow())
        #expect(row.cells.map(\.column) == [1, 2, 3, 4])
        #expect(row.cells.map(\.value) == expected)
        #expect(row.formula(atColumn: 4) == "1+1")
    }

    @Test(arguments: [
        #"<row r="1048577"/>"#, #"<row r="0"><c><v>1</v></c></row>"#,
        #"<row><c r="XFE1"><v>2</v></c></row>"#, #"<row><c r="A2"/></row>"#,
        #"<row><c r="A0"><v>3</v></c></row>"#, #"<row><c r="XFD1"/><c/></row>"#,
        #"<row><c r="A1"><v>1</v></c><c r="A1"><v>2</v></c></row>"#,
        #"<row><c r="A1"/><c r="B1"/><c r="A1"/></row>"#,
        #"<row><c s="406"><v>1</v></c></row>"#,
        #"<row><c t="b"><v>2</v></c></row>"#, #"<row><c t="n"><v>abc</v></c></row>"#,
        #"<row><c><v>NaN</v></c></row>"#, #"<row><c t="d"><v>notadate</v></c></row>"#,
        #"<row><c t="other"><v>0</v></c></row>"#, #"<row><c t="other"><f>1</f></c></row>"#
    ])
    func invalidRow(_ xml: String) throws {
        let bytes = try fixture(xml)
        #expect(throws: OfficeError.self) { try Workbook(data: bytes) }
        let stream = try StreamingXLSXReader(data: bytes).rows()
        #expect(throws: OfficeError.self) { try stream.nextRow() }
    }

    @Test func unsupportedWorksheetEncoding() throws {
        let bytes = try fixture("<row/>", declaration: #"<?xml version="1.0" encoding="ISO-8859-1"?>"#)
        #expect(throws: OfficeError.self) { try Workbook(data: bytes) }
        let stream = try StreamingXLSXReader(data: bytes).rows()
        #expect(throws: OfficeError.self) { try stream.nextRow() }
    }

    @Test func absentAndEmptyFormulaResults() throws {
        let bytes = try fixture("""
        <row><c t="str"><f>"hi"</f></c><c t="e"><f>1/0</f></c>
        <c t="str"><f>"saved empty"</f><v/></c><c t="str"><f>"saved empty"</f><v></v></c>
        <c><f>2+3</f><v>99</v></c><c t="e"><f>1/0</f><v>#N/A</v></c></row>
        """)
        let book = try Workbook(data: bytes)
        let stream = try StreamingXLSXReader(data: bytes).rows()
        let row = try #require(try stream.nextRow())
        #expect(row.cells.map(\.value) == [.blank, .blank, .text(""), .text(""), .number(99), .error(.na)])
        #expect(try book.csv() == "hi,#DIV/0!,,,99,#N/A")
        #expect(book.plainText().contains("hi\t#DIV/0!\t\t\t99\t#N/A"))
    }

    @Test func nonfiniteDatesDoNotCommitTheRow() throws {
        var bytes = Data()
        let writer = StreamingXLSXWriter(sheetName: "Test") { bytes.append($0) }
        for value in [Double.nan, .infinity, -.infinity] {
            #expect(throws: OfficeError.self) { try writer.writeRow([.date(Date(timeIntervalSince1970: value))]) }
        }
        try writer.writeRow([.number(42)])
        try writer.finish()
        #expect(try Workbook(data: bytes).sheets[0]["A1"]?.value == .number(42))
    }

    @Test(arguments: [DelimitedTextOptions.csv, .tsv])
    func delimitedNumbersRoundTrip(_ options: DelimitedTextOptions) throws {
        let numbers: [Double] = [
            0.1 + 0.2, 1.0 / 3, 1e-7 / 3, .leastNonzeroMagnitude, .greatestFiniteMagnitude, -0.0,
            123456789012345.67, -1.2345678901234567e+20
        ]
        let ids = ["007", "1234567890123456", "4111111111111111", "1234567890123456789"]
        let integers: [Double] = [9_007_199_254_740_992, 9_007_199_254_740_994]
        let cells = (numbers + integers).map { Cell(.number($0)) } + ids.map { Cell(.text($0)) }
        let sheet = Worksheet(name: "Data", rows: [cells])
        let output = try sheet.csv(options: options)
        let fields = output.split(separator: options.separator).map(String.init)
        #expect(fields.prefix(numbers.count).compactMap { Double($0) } == numbers)
        let expectedText = ["9007199254740992", "9007199254740994"] + ids
        #expect(Array(fields.dropFirst(numbers.count)) == expectedText)
        let imported = try Worksheet(csv: output, options: options)
        for (i, value) in numbers.enumerated() {
            guard case .number(let result) = imported[1, i + 1]?.value else {
                Issue.record("Expected a number for \(value)")
                continue
            }
            #expect(result.bitPattern == value.bitPattern)
        }
        for (i, text) in expectedText.enumerated() {
            #expect(imported[1, numbers.count + i + 1]?.value == .text(text))
        }
        #expect(Workbook(sheets: [sheet]).plainText().contains("0.3\t"))
    }

    @Test func utf16WithoutMark() throws {
        let text = "名前,住所\r\n東京,大阪\r\n"
        for little in [false, true] {
            let data = Data(text.utf16.flatMap { unit in
                let bytes = [UInt8(truncatingIfNeeded: unit), UInt8(unit >> 8)]
                return little ? bytes : Array(bytes.reversed())
            })
            let sheet = try Worksheet(csv: data)
            #expect(["A1", "B1", "A2", "B2"].compactMap { sheet[$0]?.value } == [.text("名前"), .text("住所"), .text("東京"), .text("大阪")])
        }
    }
}
