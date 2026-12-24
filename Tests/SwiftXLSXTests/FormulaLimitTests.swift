import Foundation
import SwiftXLSX
import Testing

/// One formula must not stop the program, need gigabytes or run without end.
@Suite("Formula limits")
struct FormulaLimitTests {
    private static func value(_ formula: String, saved: CellValue = .blank) -> CellValue? {
        // On a sheet of its own, so that a formula over the whole data sheet does not include itself.
        var sheet = Worksheet(name: "Formula")
        sheet["A1"] = Cell(saved, formula: formula.replacingOccurrences(of: "A1:", with: "Data!A1:"))
        var book = Workbook(sheets: [Worksheet(name: "Data", rows: [[1], [2], [3]]), sheet])
        book.recalculate()
        return book.sheets[1]["A1"]?.value
    }

    @Test("Arrays that are too large give an error", arguments: [
        "SUM(A1:XFD1048576*2)", "SUM(SEQUENCE(1048576,16384))", "ROWS(EXPAND(1,1048576,16384,0))", "SUM(VSTACK(A1:XFD1048576,1))",
        "SUM(SEQUENCE(1048576)*SEQUENCE(1,16384))", "SUM(MAKEARRAY(4E18,4E18,LAMBDA(a,b,1)))", "SUM(RANDARRAY(4E18,4E18))",
        "SUM(WRAPROWS(A1:A3,2E9,0))", "SUM(MINVERSE(MUNIT(2000)))", "SUM(TRANSPOSE(A1:XFD1048576))",
        "ROWS(PIVOTBY(SEQUENCE(2100),SEQUENCE(2100),SEQUENCE(2100),SUM))"
    ])
    func arrays(formula: String) {
        #expect(Self.value(formula) == .error(.num))
    }

    @Test("Whole columns still work, and a saved value survives a formula that needs too much")
    func ordinarySizes() {
        #expect(Self.value("SUM(Data!A:A*2)") == .number(12))
        #expect(Self.value("SUM(A1:A1048576*2)") == .number(12))
        #expect(Self.value("SUM(A1:XFD1048576)") == .number(6))
        #expect(Self.value("SUM(A1:XFD1048576*2)", saved: .number(12)) == .number(12))
    }

    @Test("Extreme arguments give an error", arguments: [
        "QUARTILE.EXC(A1:A3,9.3E18)", "LARGE(A1:A3,9.3E18)", "VDB(1,0,1E300,0,1E300)", "DB(1,0,1E300,1)", "PRICEMAT(3,1E300,1,1,1,1)",
        "COUPNUM(0,-1E300,1)", "NETWORKDAYS(1,1E300)", "WORKDAY(1,1,1E300)", "WORKDAY(1,2.5E9)",
        "CONFIDENCE.NORM(0.5,0,1E300)", "HYPGEOM.DIST(1E8,1E9,1E9,2E9,TRUE)",
        "POISSON.DIST(1E300,1E9,TRUE)", "BINOM.DIST(1E9,1E300,0.5,TRUE)", "BINOM.INV(1E300,0.5,0.5)", "CUMIPMT(0.1,1E9,1000,1,1E9,0)"
    ])
    func extremeArguments(formula: String) {
        #expect(Self.value(formula) == .error(.num))
    }

    @Test("Text that does not fit into a cell is an error, however it is built", arguments: [
        "REPT(\"abc\",3E18)", "SUBSTITUTE(REPT(\"a\",32767),\"a\",REPT(\"b\",32767))", "REPT(\"a\",32767)&\"b\"",
        "CONCAT(REPT(\"a\",32767),1)", "TEXTJOIN(\",\",TRUE,SEQUENCE(20000))"
    ])
    func longText(formula: String) {
        #expect(Self.value(formula) == .error(.value))
        #expect(Self.value("LEN(REPT(\"a\",32767))") == .number(32_767))
    }

    /// Calculated with 50 digits.
    @Test("Poisson and binomial probabilities are exact", arguments: [
        ("POISSON.DIST(1E9,1E9,TRUE)", 0.500008410441739), ("BINOM.DIST(1E9,2E9,0.5,TRUE)", 0.5000089206205796),
        ("POISSON.DIST(3,2.5,TRUE)", 0.757576133133066), ("POISSON.DIST(1000,1000,TRUE)", 0.508409367168506),
        ("POISSON.DIST(1000,1000,FALSE)", 0.0126146113487215),
        ("BINOM.DIST(3,10,0.3,TRUE)", 0.6496107184), ("BINOM.DIST(500,1000,0.5,TRUE)", 0.51261250908918),
        ("BINOM.DIST(500,1000,0.5,FALSE)", 0.0252250181783608),
        ("BINOM.DIST(0,5,0,TRUE)", 1), ("BINOM.DIST(4,5,1,TRUE)", 0), ("BINOM.DIST(5,5,1,FALSE)", 1), ("POISSON.DIST(0,0,FALSE)", 1)
    ])
    func distributions(formula: String, expected: Double) throws {
        guard case .number(let result)? = Self.value(formula) else {
            Issue.record("\(formula) gave no number")
            return
        }
        #expect(abs(result - expected) <= 1e-11 * max(expected, 1e-3))
    }
}
