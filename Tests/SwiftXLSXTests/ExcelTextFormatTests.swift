import SwiftXLSX
import Testing

@Suite("Excel TEXT format results")
struct ExcelTextFormatTests {
    // Expected strings include Excel's alignment spaces and literal separators.
    @Test("Scientific notation and fraction placeholders", arguments: [
        ("123456.789", "|0000.0000|e-|0|", "|0012.3457|e|4|"),
        ("0.0000123456789", "|####.####|e-|#|", "|1234.5679|e|-8|"),
        ("0", "|#.#|e+|#|", "|0.|e|+0|"),
        ("123456.789", "|#%e-#|", "|1%e5|"),
        ("1234567", "?,?????????", "    1,234,567"),
        ("23.75", #"|#-#-#\:#/#|"#, "|-2-3:3/4|"),
        ("0.75", #"|#\:#/#|"#, "|3/4|"),
        ("1", #"|#\:#=/=?|"#, "|1      |")
    ])
    func numeric(_ value: String, _ format: String, _ expected: String) {
        #expect(Workbook().evaluate("TEXT(\(value),\"\(format)\")") == .text(expected))
    }

    @Test("Elapsed units, clock case and adjacent quoted literals")
    func clockAndText() {
        let book = Workbook()
        #expect(book.evaluate(#"TEXT(-3.14159,"[h]:m:s.000")"#) == .text("-75:23:53.376"))
        #expect(book.evaluate(#"TEXT(3.14159,"s:m [hh]")"#) == .text("53:23 75"))
        #expect(book.evaluate(#"TEXT(3.14159,"[h] h")"#) == .text("75 75"))
        #expect(book.evaluate(#"TEXT(0.75,"h am/pm")"#) == .text("6 PM"))
        #expect(book.evaluate(#"TEXT(1,"""h""""I""")"#) == .text("hI"))
        #expect(book.evaluate(#"TEXT("L0001","")"#) == .text("L0001"))
    }

    @Test func formatDirectivesNeedContentForTextButNotCells() {
        let book = Workbook()
        let colors = "[Red][<=100];[Blue][>100]"
        let cell = SpreadsheetFormat.formatValue(-12.5, formatCode: colors)
        #expect(cell.text == "-12.5")
        #expect(cell.colorHex == "FF0000")
        #expect(SpreadsheetFormat.formatValue(101, formatCode: colors).text == "101")
        #expect(SpreadsheetFormat.formatValue(-5, formatCode: "[Red];[Blue]").text == "5")
        #expect(SpreadsheetFormat.formatValue(5, formatCode: "[<10];0.00").text == "5")
        #expect(SpreadsheetFormat.formatValue(5, formatCode: #"[Red]"""#).text == "")
        #expect(book.evaluate(#"TEXT(5,"[Red][<=100];[Blue][>100]")"#) == .error(.value))
        #expect(book.evaluate(#"TEXT("a","[Red]")"#) == .error(.value))
        #expect(book.evaluate(#"TEXT(5,"[<10];0.00")"#) == .text("5"))
        #expect(book.evaluate(#"TEXT(15,"[<10];0.00")"#) == .text("15.00"))
        #expect(book.evaluate(#"TEXT(5,";;")"#) == .text(""))
        #expect(book.evaluate(#"TEXT(5,"General")"#) == .text("5"))
    }

    @Test func calendarAndClockTokensInTheSameSection() {
        let cases = [
            ("yyyy-mm-dd [h]:mm:ss", "2024-02-29 1088438:24:00"),
            ("[h]:mm yyyy-mm-dd", "1088438:24 2024-02-29"),
            ("[mm]:ss mm", "65306304:00 02"), ("d mm hh:mm mm", "29 02 14:24 02"),
            ("hh dd mm", "14 29 24"), ("mm dd ss", "02 29 00"), ("mm [ss]", "02 3918378240"),
            (#"mm "x" ss"#, "24 x 00"), ("[h] mm yyyy", "1088438 24 2024")
        ]
        for (code, text) in cases {
            #expect(SpreadsheetFormat.formatValue(45351.6, formatCode: code).text == text, "\(code)")
        }
    }

    @Test func fixedWidthBeforeScientificNotation() {
        let book = Workbook()
        #expect(book.evaluate(#"1E-18&"""#) == .text("0.000000000000000001"))
        #expect(book.evaluate(#"1E-19&"""#) == .text("1E-19"))
        #expect(book.evaluate("COMPLEX(1E-19,1)") == .text("0.0000000000000000001+i"))
        #expect(book.evaluate("COMPLEX(1.2E-19,1)") == .text("1.2E-19+i"))
        #expect(book.evaluate("COMPLEX(1E20,-1)") == .text("100000000000000000000-i"))
        #expect(book.evaluate(#"1.23456789012345E-9&"""#) == .text("1.23456789012345E-09"))
        #expect(book.evaluate("LEN(1E17)") == .number(18))
    }
}
