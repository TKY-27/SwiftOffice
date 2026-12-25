import Foundation
import Testing
@testable import SwiftOfficeCore
@testable import SwiftXLSX

@Suite struct WorksheetReadBoundaryTests {
    @Test func estimateCellCountHintEmptyTinyBoundaryAndHostileInputs() {
        #expect(Worksheet.estimateCellCountHint(Data(), remaining: 1_000_000) == 0)
        #expect(Worksheet.estimateCellCountHint(Data("<c r=\"A1\"/>".utf8), remaining: 1_000_000) == 0)
        // Below 65_536 threshold returns 0.
        let justBelow = Data(repeating: 0x20, count: 65_535)
        #expect(Worksheet.estimateCellCountHint(justBelow, remaining: 10_000_000) == 0)
        // At 65_536 with `<c ` right at the trailing boundary (bytes.count - 3..<bytes.count).
        var atBoundary = Data(repeating: 0x20, count: 65_533)
        atBoundary.append(contentsOf: "<c ".utf8)
        #expect(atBoundary.count == 65_536)
        #expect(Worksheet.estimateCellCountHint(atBoundary, remaining: 10_000_000) == 1)
        // Comment marker `<!` aborts the heuristic safely.
        var withComment = Data("<!-- ".utf8)
        withComment.append(Data(repeating: 0x20, count: 65_536))
        #expect(Worksheet.estimateCellCountHint(withComment, remaining: 10_000_000) == 0)
        // Zero remaining budget clamps hint to 0.
        #expect(Worksheet.estimateCellCountHint(atBoundary, remaining: 0) == 0)
    }

    @Test func parseASCIIIntMatchesStdlibIntIncludingSignsWhitespaceAndOverflow() {
        let samples = ["", "0", "42", "+5", "-5", " 5", "5 ", " 5 ", "+0", "9999999999999999999999999", "12a", "\t7"]
        for sample in samples {
            #expect(Worksheet.parseASCIIInt(sample) == Int(sample), "mismatch for \(sample.debugDescription)")
        }
    }

    @Test func signedRowAttributeAndConditionalDateFormatMatchSlowPath() throws {
        var sheet = Worksheet(name: "S")
        sheet["A1"] = Cell(.number(1))
        let baseData = try Workbook(sheets: [sheet]).data()
        var pkg = try OPCPackage(data: baseData)
        let customSheet = """
            <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
            <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
              <sheetData>
                <row r="+5"><c r="A5" s="1"><v>45000</v></c><c r="B5" s="1"><v>-10</v></c></row>
              </sheetData>
            </worksheet>
            """
        let customStyles = """
            <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
            <styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
              <numFmts count="1"><numFmt numFmtId="164" formatCode="yyyy-mm-dd;0.00"/></numFmts>
              <fonts count="1"><font/></fonts>
              <fills count="1"><fill><patternFill patternType="none"/></fill></fills>
              <borders count="1"><border/></borders>
              <cellXfs count="2">
                <xf numFmtId="0" fontId="0" fillId="0" borderId="0"/>
                <xf numFmtId="164" fontId="0" fillId="0" borderId="0" applyNumberFormat="1"/>
              </cellXfs>
            </styleSheet>
            """
        pkg.setBinaryPart("/xl/worksheets/sheet1.xml", contentType: nil, data: Data(customSheet.utf8))
        pkg.setBinaryPart("/xl/styles.xml", contentType: nil, data: Data(customStyles.utf8))
        let reopened = try Workbook(data: try pkg.serialize())
        let loaded = try #require(reopened.sheets.first)
        if case .date = loaded["A5"]?.value {
            // Positive section is yyyy-mm-dd -> calendar date.
        } else {
            Issue.record("Expected A5 to decode as .date, got \(String(describing: loaded["A5"]?.value))")
        }
        #expect(loaded["B5"]?.value == .number(-10))
        #expect(loaded["A1"] == nil)
        let stream = try StreamingXLSXReader(data: pkg.serialize()).rows()
        let row = try #require(try stream.nextRow())
        #expect(row.rowIndex == 5)
        #expect(row.value(atColumn: 1) == loaded["A5"]?.value)
        #expect(row.value(atColumn: 2) == .number(-10))
    }
}
