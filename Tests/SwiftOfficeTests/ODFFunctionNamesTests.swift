@testable import SwiftOffice
import Testing

@Suite("Function names of OpenFormula")
struct ODFFunctionNamesTests {
    /// OpenDocument has names and optional arguments of its own. `FDIST` even means the other tail in Excel.
    @Test(arguments: [
        ("LEGACY.FDIST([.A1];2;3)", "FDIST(A1,2,3)"), ("FDIST([.A1];2;3)", "F.DIST(A1,2,3,TRUE())"),
        ("COM.MICROSOFT.F.DIST(1;2;3;0)", "F.DIST(1,2,3,0)"), ("LOGNORMDIST(4)", "LOGNORM.DIST(4,0,1,TRUE())"),
        ("LOGNORMDIST(4;1;2;FALSE())", "LOGNORM.DIST(4,1,2,FALSE())"), ("BETADIST(1;2;3;0;4)", "BETADIST(1,2,3,0,4)"),
        ("1+BETADIST(FDIST(1;2;3);2;3;0;4;1)", "1+BETA.DIST(F.DIST(1,2,3,TRUE()),2,3,1,0,4)"),
        ("COM.MICROSOFT.CEILING(5;2)", "CEILING(5,2)"), ("CEILING(5;2)", "CEILING.MATH(5,2)"),
        ("ROUND(IF([.A1]);ROUND(2.5))", "ROUND(IF(A1,TRUE(),FALSE()),ROUND(2.5,0))"), ("formula([.A1])", "FORMULATEXT(A1)")
    ])
    func openFormulaFunctionsHaveTheirNameInExcel(formula: String, expected: String) {
        #expect(OpenFormulaConverter.toExcelFormula("of:=" + formula) == expected)
    }

    @Test(arguments: [
        "FDIST(A1,2,3)", "F.DIST(1,2,3,0)", "CEILING(5,2)", "CEILING.MATH(5,2)", "NORMSDIST(1)", "NORM.S.DIST(1,1)", "SKEW.P(A1:A3)",
        "XLOOKUP(1,A1:A3,B1:B3)", "SUM(A1:A3,\"CEILING(\")"
    ])
    func functionsKeepTheirMeaningInOpenFormula(formula: String) {
        #expect(OpenFormulaConverter.toExcelFormula(OpenFormulaConverter.toOpenFormula(formula)) == formula)
    }

    @Test func openFormulaNamesOfExcelFunctions() {
        #expect(OpenFormulaConverter.toOpenFormula("FDIST(1,2,3)+XLOOKUP(1,A1,B1)")
            == "of:=LEGACY.FDIST(1;2;3)+COM.MICROSOFT.XLOOKUP(1;[.A1];[.B1])")
        #expect(OpenFormulaConverter.toExcelFormula("oooc:=FDIST(1;2;3)+ROUND(1.5)") == "FDIST(1,2,3)+ROUND(1.5,0)")
        #expect(OpenFormulaConverter.toExcelFormula("msoxl:=CEILING(5,2)") == "CEILING(5,2)")
    }
}
