import Foundation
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
        ("ROUND(IF([.A1]);ROUND(2.5))", "ROUND(IF(A1,TRUE(),FALSE()),ROUND(2.5,0))"), ("formula([.A1])", "FORMULATEXT(A1)"),
        ("ROUND()+IF()", "ROUND()+IF()"), ("AREAS([.A1]~[.B2])", "AREAS((A1,B2))"), ("SUM(1;[.A1]~[.B2];2)", "SUM(1,(A1,B2),2)"),
        ("COM.MICROSOFT.LET(round;ROUND(2.5);round(2))+ROUND(3)", "LET(round,ROUND(2.5,0),round(2))+ROUND(3,0)"),
        ("COM.MICROSOFT.LAMBDA(fdist;fdist(1;2;3))(4;5)", "LAMBDA(fdist,fdist(1,2,3))(4,5)")
    ])
    func openFormulaFunctionsHaveTheirNameInExcel(formula: String, expected: String) {
        #expect(OpenFormulaConverter.toExcelFormula("of:=" + formula) == expected)
    }

    @Test(arguments: [
        "FDIST(A1,2,3)", "F.DIST(1,2,3,0)", "CEILING(5,2)", "CEILING.MATH(5,2)", "NORMSDIST(1)", "NORM.S.DIST(1,1)", "SKEW.P(A1:A3)",
        "XLOOKUP(1,A1:A3,B1:B3)", "SUM(A1:A3,\"CEILING(\")",
        "IFERROR(LET(round,LAMBDA(x,x+1),round(2)),99)", "LET(a1x,CEILING(5,2),ceiling,LAMBDA(x,y,x),ceiling(1,2)+a1x)",
        "AREAS((A1,B2))", "INDEX((A1:B2,D4),1,1,2)", "LAMBDA(x,y,x)(1,2)", "SUM({1,2;3,4},'CEILING(1,2)'!A1)", "SUM(A1,B2,C:C,1:2)"
    ])
    func functionsKeepTheirMeaningInOpenFormula(formula: String) {
        #expect(OpenFormulaConverter.toExcelFormula(OpenFormulaConverter.toOpenFormula(formula)) == formula)
    }

    /// The cumulative argument moves although the text has more bytes than Excel has characters.
    @Test func aLongCallInAnotherScript() {
        let part = "LEN(\"" + String(repeating: "界", count: 200) + "\")>0"
        let test = "AND(" + Array(repeating: part, count: 15).joined(separator: ";") + ")"
        let formula = OpenFormulaConverter.toExcelFormula("of:=BETADIST(0.5;1;1;0;1;" + test + ")")
        #expect(formula == "BETA.DIST(0.5,1,1," + test.replacingOccurrences(of: ";", with: ",") + ",0,1)")
    }

    @Test func openFormulaNamesOfExcelFunctions() {
        #expect(OpenFormulaConverter.toOpenFormula("FDIST(1,2,3)+XLOOKUP(1,A1,B1)")
            == "of:=LEGACY.FDIST(1;2;3)+COM.MICROSOFT.XLOOKUP(1;[.A1];[.B1])")
        #expect(OpenFormulaConverter.toExcelFormula("oooc:=FDIST(1;2;3)+ROUND(1.5)") == "FDIST(1,2,3)+ROUND(1.5,0)")
        #expect(OpenFormulaConverter.toExcelFormula("msoxl:=CEILING(5,2)") == "CEILING(5,2)")
    }
}
