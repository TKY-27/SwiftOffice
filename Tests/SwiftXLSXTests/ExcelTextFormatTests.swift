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
}
