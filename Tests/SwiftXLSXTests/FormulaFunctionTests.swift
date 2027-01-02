import Foundation
import Testing
@testable import SwiftXLSX

@Suite("Formula functions: names of Excel 2007, statistical tests and how text is counted")
struct FormulaFunctionTests {
    private func evaluate(_ formula: String, in sheet: Worksheet = Worksheet(name: "S"), codePoints: Bool = false) -> CellValue? {
        var sheet = sheet
        sheet["Z100"] = Cell(formula: formula)
        var workbook = Workbook(sheets: [sheet])
        workbook.countsCodePoints = codePoints
        workbook.recalculate()
        return workbook.sheets[0]["Z100"]?.value
    }

    private func expect(_ formula: String, _ expected: Double, in sheet: Worksheet = Worksheet(name: "S")) {
        guard case .number(let value)? = evaluate(formula, in: sheet) else {
            Issue.record("\(formula) gives \(String(describing: evaluate(formula, in: sheet)))")
            return
        }
        #expect(abs(value - expected) <= 1e-7 * max(1, abs(expected)), "\(formula) = \(value), expected \(expected)")
    }

    @Test("Results of the examples in Microsoft's documentation", arguments: [
        ("BETADIST(2,8,10,1,3)", 0.6854706), ("BETAINV(0.685470581,8,10,1,3)", 2), ("COVAR({3,2,4,5,6},{9,7,12,15,17})", 5.2),
        ("GAMMADIST(10.00001131,9,2,FALSE)", 0.032639), ("GAMMAINV(0.068094,9,2)", 10.0000112),
        ("HYPGEOMDIST(1,4,8,20)", 0.363261), ("LOGNORMDIST(4,3.5,1.2)", 0.0390836), ("LOGINV(0.039084,3.5,1.2)", 4.0000252),
        ("NEGBINOMDIST(10,5,0.25)", 0.0550487), ("CHITEST({58,35;11,25;10,23},{45.35,47.65;17.56,18.44;16.09,16.91})", 0.0003082),
        ("FTEST({6,7,9,15,21},{20,28,31,38,40})", 0.64831785), ("ZTEST({3,6,7,8,6,5,4,2,1,9},4)", 0.090574),
        ("TTEST({3,4,5,8,9,1,2,4,5},{6,19,3,2,14,4,5,17,1},2,1)", 0.196016),
        ("AMORDEGRC(2400,DATE(2008,8,19),DATE(2008,12,31),300,1,0.15,1)", 776),
        ("AMORLINC(2400,DATE(2008,8,19),DATE(2008,12,31),300,1,0.15,1)", 360)
    ] as [(String, Double)])
    func documentedExamples(formula: String, expected: Double) {
        guard case .number(let value)? = evaluate(formula) else { Issue.record("\(formula) gives no number"); return }
        #expect(abs(value - expected) <= 1e-5 * max(1, abs(expected)), "\(formula) = \(value), expected \(expected)")
    }

    @Test("Student's test for equal and for different spreads, one and two tails (checked by numerical integration)")
    func studentTest() {
        let samples = "{3,4,5,8,9,1,2,4,5},{6,19,3,2,14,4,5,17,1}"
        expect("T.TEST(\(samples),2,2)", 0.191995887)
        expect("T.TEST(\(samples),2,3)", 0.202293923)
        expect("T.TEST(\(samples),1,3)", 0.101146962)
        #expect(evaluate("T.TEST(\(samples),3,1)") == .error(.num))
        #expect(evaluate("T.TEST({1,2,3},{1,2},2,1)") == .error(.na))
        #expect(evaluate("T.TEST({1,1},{2,2},2,2)") == .error(.div0))
    }

    @Test("STDEVA and its relatives count text in cells as 0 and TRUE as 1")
    func textInSamples() {
        var sheet = Worksheet(name: "S")
        for (row, value) in [CellValue.number(4), .text("none"), .boolean(true), .blank].enumerated() { sheet[row + 1, 1] = Cell(value) }
        expect("VARA(A1:A4)", 13.0 / 3, in: sheet)
        expect("VARPA(A1:A4)", 26.0 / 9, in: sheet)
        expect("STDEVA(A1:A4)", (13.0 / 3).squareRoot(), in: sheet)
        expect("STDEVPA(A1:A4)", (26.0 / 9).squareRoot(), in: sheet)
    }

    @Test("Dates end in the year 9999, however many months are added", arguments: [
        "EDATE(45000,1E18)", "EOMONTH(16,1E18)", "EDATE(45000,1E15)", "EDATE(45000,-1E18)", "EDATE(DATE(9999,12,1),1)"
    ])
    func monthsWithoutEnd(formula: String) {
        #expect(evaluate(formula) == .error(.num))
        expect("EDATE(DATE(9999,11,30),1)", 2_958_464)
    }

    @Test("Text functions count UTF-16 units, and code points in compatibility version 2")
    func countedText() {
        let pair = "\u{1F44D}"
        for (formula, old, new) in [
            ("LEN(\"\(pair)a\")", 3.0, 2.0), ("FIND(\"b\",\"\(pair)ab\")", 4, 3), ("SEARCH(\"B\",\"\(pair)ab\")", 4, 3),
            ("SEARCH(\"?b\",\"\(pair)ab\",2)", 3, 2), ("LEN(\"e\u{301}\")", 2, 2), ("LEN(\"a\"&CHAR(13)&CHAR(10)&\"b\")", 4, 4),
            ("FIND(CHAR(10),\"a\"&CHAR(13)&CHAR(10)&\"b\")", 3, 3), ("SEARCH(CHAR(10),\"a\"&CHAR(13)&CHAR(10)&\"b\")", 3, 3),
            ("SEARCHB(CHAR(10),\"a\"&CHAR(13)&CHAR(10)&\"b\")", 3, 3), ("FINDB(CHAR(10),\"a\"&CHAR(13)&CHAR(10)&\"b\")", 3, 3)
        ] {
            #expect(evaluate(formula) == .number(old), "\(formula)")
            #expect(evaluate(formula, codePoints: true) == .number(new), "\(formula) in version 2")
        }
        #expect(evaluate("MID(\"\(pair)ab\",3,1)") == .text("a"))
        #expect(evaluate("MID(\"\(pair)ab\",3,1)", codePoints: true) == .text("b"))
        #expect(evaluate("REPLACE(\"\(pair)ab\",3,1,\"X\")") == .text("\(pair)Xb"))
        #expect(evaluate("REPLACE(\"\(pair)ab\",3,1,\"X\")", codePoints: true) == .text("\(pair)aX"))
        #expect(evaluate("LEFT(\"\(pair)ab\",2)") == .text("\(pair)a"))
        #expect(evaluate("RIGHT(\"ab\(pair)\",1E6)") == .text("ab\(pair)"))
        #expect(evaluate("EXACT(\"\u{E9}\",\"e\u{301}\")") == .boolean(false))
        #expect(evaluate("ENCODEURL(\"a b/\u{E9}\")") == .text("a%20b%2F%C3%A9"))
    }

    @Test("The compatibility version comes from the file and stays in it")
    func compatibilityVersion() throws {
        var sheet = Worksheet(name: "S")
        sheet["A1"] = Cell(formula: "LEN(\"\u{1F44D}\")")
        let plain = try Workbook(sheets: [sheet]).data()
        #expect(try !Workbook(data: plain).countsCodePoints)

        var package = try OPCPackage(data: plain)
        let xml = String(decoding: try #require(package.partData("/xl/workbook.xml")), as: UTF8.self)
        let version = "<extLst><ext uri=\"{D14903EA-33C4-47F7-8F05-3474C54BE107}\" xmlns:xlwcv=\""
            + "http://schemas.microsoft.com/office/spreadsheetml/2024/workbookCompatibilityVersion\">"
            + "<xlwcv:version setVersion=\"2\"/></ext></extLst></workbook>"
        package.setBinaryPart("/xl/workbook.xml", data: Data(xml.replacingOccurrences(of: "</workbook>", with: version).utf8))
        var workbook = try Workbook(data: package.serialize())
        workbook.recalculate()
        #expect(workbook.sheets[0]["A1"]?.value == .number(1))
        #expect(try Workbook(data: workbook.data()).countsCodePoints)
    }

    @Test("Saved formulas have the prefix of the file format exactly where Microsoft's list has it", arguments: [
        ("IMSECH(1)", "_xlfn.IMSECH(1)"), ("IMCSCH(1)", "_xlfn.IMCSCH(1)"), ("T.TEST(A1:A2,B1:B2,1,1)", "_xlfn.T.TEST(A1:A2,B1:B2,1,1)"),
        ("Z.TEST(A1:A2,1)", "_xlfn.Z.TEST(A1:A2,1)"), ("IMEXP(1)", "IMEXP(1)"), ("IMLN(1)", "IMLN(1)"), ("IMLOG2(1)", "IMLOG2(1)"),
        ("TTEST(A1:A2,B1:B2,1,1)", "TTEST(A1:A2,B1:B2,1,1)"), ("ISO.CEILING(1)", "ISO.CEILING(1)"),
        ("NETWORKDAYS.INTL(1,2)", "NETWORKDAYS.INTL(1,2)")
    ])
    func prefixes(formula: String, saved: String) throws {
        var sheet = Worksheet(name: "S")
        sheet["D1"] = Cell(formula: formula)
        let package = try OPCPackage(data: try Workbook(sheets: [sheet]).data())
        let xml = String(decoding: try #require(package.partData("/xl/worksheets/sheet1.xml")), as: UTF8.self)
        #expect(xml.contains("<f>\(saved)</f>"))
    }
}
