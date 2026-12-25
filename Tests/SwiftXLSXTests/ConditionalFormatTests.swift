import Foundation
import SwiftOfficeCore
import SwiftOfficeRender
@testable import SwiftXLSX
import Testing

#if os(WASI)
/// A time limit there always waits until it is over, because one thread runs both.
private let stopsSlowRules = ConditionTrait.enabled(if: true)
#else
private let stopsSlowRules = TimeLimitTrait.timeLimit(.minutes(15))
#endif

/// What the pages of a workbook show of the conditional formats in its file.
@Suite("Conditional formats on pages")
struct ConditionalFormatTests {
    /// Thursday, 14 March 2024.
    private static let today = Date(timeIntervalSince1970: 1_710_374_400)

    // MARK: - Which cells a rule applies to

    /// Column A has numbers, column B texts, column C other kinds of values, and column D the days around `today`.
    private static let values: [[CellValue]] = [
        [1, "apple", .blank, .number(45_365)],
        [2, "Pineapple", .error(.na), .number(45_364.5)],
        [2, "pear", " ", .number(45_366)],
        [10, "APPLE", 0, .number(45_350)],
        [20, "fig", true, .number(45_330)]
    ]

    private static func rule(
        _ type: String, _ formulas: String..., on range: String, attributes: String = "", dxf: Int = 0, priority: Int = 1
    ) -> String {
        let children = formulas.map { "<formula>\($0)</formula>" }.joined()
        return """
        <conditionalFormatting sqref="\(range)"><cfRule type="\(type)" dxfId="\(dxf)" priority="\(priority)" \(attributes)>\(children)\
        </cfRule></conditionalFormatting>
        """
    }

    private static let ruleCases: [(String, String)] = [
        // A blank cell counts as 0, and text is greater than any number.
        (rule("cellIs", "2", on: "A1:A5", attributes: "operator=\"greaterThan\""), "A4 A5"),
        (rule("cellIs", "5", on: "A1:C5", attributes: "operator=\"lessThan\""), "A1 A2 A3 C1 C4"),
        (rule("cellIs", "1000", on: "A1:B5", attributes: "operator=\"greaterThan\""), "B1 B2 B3 B4 B5"),
        (rule("cellIs", "10", "2", on: "A1:A5", attributes: "operator=\"between\""), "A2 A3 A4"),
        (rule("cellIs", "2", "10", on: "A1:A5", attributes: "operator=\"notBetween\""), "A1 A5"),
        (rule("cellIs", "\"apple\"", on: "B1:B5", attributes: "operator=\"equal\""), "B1 B4"),
        (rule("cellIs", "$A$4", on: "A1:A5", attributes: "operator=\"greaterThanOrEqual\""), "A4 A5"),
        (rule("cellIs", "A1", on: "A2:A5", attributes: "operator=\"equal\""), "A3"),
        (rule("expression", "$A1=2", on: "A1:B5"), "A2 A3 B2 B3"),
        (rule("expression", "A1", on: "C1:C2"), "C1 C2"),
        (rule("expression", "", "$A1=2", on: "A1:A5"), "A2 A3"),
        (rule("expression", "SUM((A$1:A$5&gt;5)*1)=ROW()", on: "A1:A5"), "A2"),
        (rule("top10", on: "A1:A5", attributes: "rank=\"2\""), "A4 A5"),
        (rule("top10", on: "A1:A5", attributes: "rank=\"2\" bottom=\"1\""), "A1 A2 A3"),
        (rule("top10", on: "A1:A5", attributes: "rank=\"50\" percent=\"1\""), "A4 A5"),
        (rule("aboveAverage", on: "A1:A5"), "A4 A5"),
        (rule("aboveAverage", on: "A1:A5", attributes: "aboveAverage=\"0\""), "A1 A2 A3"),
        (rule("aboveAverage", on: "A1:A5", attributes: "stdDev=\"1\""), "A5"),
        (rule("aboveAverage", on: "A2:A3", attributes: "equalAverage=\"1\""), "A2 A3"),
        // The average of 2 and 10 is 6, with a deviation of 4. Both are on the limit, not beyond it.
        (rule("aboveAverage", on: "A3:A4", attributes: "stdDev=\"1\""), ""),
        (rule("aboveAverage", on: "A3:A4", attributes: "stdDev=\"1\" aboveAverage=\"0\""), ""),
        (rule("top10", on: "A1:A5", attributes: "rank=\"0\" percent=\"1\""), ""),
        (rule("top10", on: "A1:A5", attributes: "rank=\"1\" percent=\"1\""), "A5"),
        (rule("aboveAverage", on: "A2:A3"), ""),
        (rule("duplicateValues", on: "A1:C5"), "A2 A3 B1 B4"),
        (rule("uniqueValues", on: "B1:B5"), "B2 B3 B5"),
        (rule("containsText", on: "B1:B5", attributes: "text=\"apple\""), "B1 B2 B4"),
        (rule("containsText", "NOT(ISERROR(SEARCH(&quot;p?a&quot;,B1)))", on: "B1:B5", attributes: "text=\"x\""), "B3"),
        (rule("notContainsText", on: "B1:B5", attributes: "text=\"apple\""), "B3 B5"),
        (rule("beginsWith", on: "B1:B5", attributes: "text=\"p\""), "B2 B3"),
        (rule("endsWith", on: "B1:B5", attributes: "text=\"le\""), "B1 B2 B4"),
        (rule("containsBlanks", on: "C1:C5"), "C1 C3"),
        (rule("notContainsBlanks", on: "C1:C5"), "C4 C5"),
        (rule("containsErrors", on: "C1:C5"), "C2"),
        (rule("notContainsErrors", on: "C1:C5"), "C1 C3 C4 C5"),
        (rule("timePeriod", on: "D1:D5", attributes: "timePeriod=\"today\""), "D1"),
        (rule("timePeriod", on: "D1:D5", attributes: "timePeriod=\"yesterday\""), "D2"),
        (rule("timePeriod", on: "D1:D5", attributes: "timePeriod=\"tomorrow\""), "D3"),
        (rule("timePeriod", on: "D1:D5", attributes: "timePeriod=\"last7Days\""), "D1 D2"),
        (rule("timePeriod", on: "D1:D5", attributes: "timePeriod=\"thisWeek\""), "D1 D2 D3"),
        (rule("timePeriod", on: "D1:D5", attributes: "timePeriod=\"thisMonth\""), "D1 D2 D3"),
        (rule("timePeriod", on: "D1:D5", attributes: "timePeriod=\"lastMonth\""), "D4 D5"),
        // The references count from the corner of the area around all ranges, which is A1 here.
        (rule("expression", "$A1=20", on: "B4:B5 A1:A3"), "B5"),
        // A formula that cannot be read or gives an error applies to no cell.
        (rule("expression", "A1+", on: "A1:A5"), ""),
        (rule("expression", "1/0", on: "A1:A5"), "")
    ]

    @Test("Rules apply to the cells that Excel shows", arguments: ruleCases)
    func matches(rules: String, expected: String) throws {
        let page = try Fixture(rows: Self.values, formats: rules).page(on: Self.today)
        #expect(page.cells(filled: "00FF00") == expected)
    }

    @Test func formulasUseOtherSheetsNamesAndSavedResults() throws {
        var fixture = Fixture(rows: [[1], [2], [3]], formats: """
        \(Self.rule("cellIs", "Limits!$B$2", on: "A1:A3", attributes: "operator=\"equal\""))
        """)
        fixture.others = [Worksheet(name: "Limits", rows: [[0, 0], [0, 3]])]
        #expect(try fixture.page().cells(filled: "00FF00") == "A3")
        fixture.names = ["Goal": "Limits!$B$2", "Before": "Data!A1048576"]
        fixture.formats = Self.rule("expression", "A1=Goal-1", on: "A1:A3")
        #expect(try fixture.page().cells(filled: "00FF00") == "A2")
        fixture.formats = Self.rule("expression", "Before=2", on: "A2:A3")
        #expect(try fixture.page().cells(filled: "00FF00") == "A3", "a relative name means the cell above")

        // Pages show the saved result, so the rule has to see it as well.
        var saved = try Fixture(rows: [[1]], formats: Self.rule("cellIs", "7", on: "A1", attributes: "operator=\"equal\"")).workbook()
        saved.sheets[0][1, 1]?.formula = "1+1"
        saved.sheets[0][1, 1]?.value = 7
        #expect(try saved.page(at: 0).cells(filled: "00FF00") == "A1")
    }

    @Test("Ranges that move with the cell", arguments: [
        ("COUNTIF($A$1:$A1,$A1)&gt;1", "A3 A4 A5"), ("COUNTIF(A2:A3,A1)&gt;0", "A1 A2 A3"),
        ("COUNTIF(A1:A$5,&quot;&gt;1&quot;)=1", "A3 A4"),
        ("COUNTIFS($A$1:$A1,$A1,$B$1:$B1,$B1)&gt;1", "A4 A5"),
        ("SUMIF(A2:A3,A1,B2:B3)=30", "A1 A3"), ("SUM(A$1:A1)=4", "A3")
    ])
    func movingRanges(formula: String, expected: String) throws {
        let rows: [[CellValue]] = [[1, 10], [2, 20], [1, 30], [2, 20], [1, 30]]
        let page = try Fixture(rows: rows, formats: Self.rule("expression", formula, on: "A1:A5")).page()
        #expect(page.cells(filled: "00FF00") == expected)
    }

    @Test func emptyCellsArePaintedAsFarAsTheContentReaches() throws {
        let fixture = Fixture(rows: [[1, .blank, 3], [], [], [4]], formats: Self.rule("expression", "MOD(ROW(),2)=0", on: "A1:Z1000"))
        #expect(try fixture.page().cells(filled: "00FF00") == "A2 A4 B2 B4 C2 C4")
        #expect(try fixture.workbook().pageCount() == 1)
    }

    // MARK: - What rules do to a cell

    @Test func ruleWithTheLowestNumberDecidesOnEachPart() throws {
        func rule(_ priority: Int, _ dxf: Int, _ attributes: String = "") -> String {
            "<cfRule type=\"expression\" dxfId=\"\(dxf)\" priority=\"\(priority)\" \(attributes)><formula>TRUE</formula></cfRule>"
        }
        func box(_ rules: String...) throws -> TextBox {
            let formats = "<conditionalFormatting sqref=\"A1\">\(rules.joined())</conditionalFormatting>"
            return try #require(Fixture(rows: [[1234.5]], formats: formats).page().box("A1"))
        }
        func style(_ box: TextBox) -> TextStyle? { box.text.paragraphs.first?.runs.first?.style }

        let both = try box(rule(2, 1), rule(1, 0))
        #expect(both.fill == .hex("00FF00"), "of the first rule")
        #expect(style(both)?.isBold == true && style(both)?.color == .hex("FF0000"), "of the second")
        #expect(both.text.plainText == "1,234.50")
        let swapped = try box(rule(2, 0), rule(3, 1), rule(1, 2))
        #expect(swapped.fill == .hex("00FF00") && style(swapped)?.isBold == false, "a rule can also turn bold off")
        let stopped = try box(rule(2, 1), rule(1, 0, "stopIfTrue=\"1\""))
        #expect(stopped.fill == .hex("00FF00") && style(stopped)?.isBold != true && stopped.text.plainText == "1234.5")
    }

    @Test func bordersChangeOnlyTheirSides() throws {
        var fixture = Fixture(rows: [[1]], formats: Self.rule("expression", "TRUE", on: "A1", dxf: 3))
        fixture.style.borders = CellBorders(top: CellBorderEdge(style: .thick), left: CellBorderEdge(style: .thick))
        let colors = try fixture.page().lines.map { "\($0.frame.width.points > 0 ? "-" : "|")\($0.stroke.color.hexString ?? "")" }
        #expect(colors.sorted() == ["-0000FF", "|000000"], "the bottom is new, the top is gone, and the left stays")
    }

    // MARK: - Data bars

    /// Starts and ends of the bars in percent of the cell, with an `x` before those in the color for negative values.
    private static func bars(_ page: OfficePage, rows: Int) throws -> [String] {
        try (1...rows).map { row in
            let cell = try #require(page.box("A\(row)")).frame
            guard let bar = page.shapes(in: cell).first else { return "" }
            let start = (bar.frame.x.points - cell.x.points) / cell.width.points
            let end = start + bar.frame.width.points / cell.width.points
            let colors: OfficeColor? = switch bar.fill {
            case .solid(let color): color
            case .linearGradient(let stops, _): stops.first?.color
            default: nil
            }
            return (colors == .hex("FF0000") ? "x" : "") + "\(Int((start * 20).rounded() * 5))-\(Int((end * 20).rounded() * 5))"
        }
    }

    /// Connects a bar with its addition, as Excel writes it.
    private static let link = """
    <ext uri="{B025F937-C7B1-47D3-B67F-A62EFF666E3E}" \
    xmlns:x14="http://schemas.microsoft.com/office/spreadsheetml/2009/9/main"><x14:id>{A}</x14:id></ext>
    """

    private static func extendedBar(_ attributes: String, _ stops: (String, String?)...) -> (String, String) {
        let limits = stops.map { "<x14:cfvo type=\"\($0.0)\">\($0.1.map { "<xm:f>\($0)</xm:f>" } ?? "")</x14:cfvo>" }.joined()
        let old = """
        <conditionalFormatting sqref="A1:A4"><cfRule type="dataBar" priority="1"><dataBar><cfvo type="min"/><cfvo type="max"/>\
        <color rgb="FF638EC6"/></dataBar><extLst>\(link)</extLst>\
        </cfRule></conditionalFormatting>
        """
        let new = """
        <x14:conditionalFormatting><x14:cfRule type="dataBar" id="{A}"><x14:dataBar minLength="0" maxLength="100" \(attributes)>\(limits)\
        <x14:negativeFillColor rgb="FFFF0000"/><x14:axisColor rgb="FF000000"/></x14:dataBar></x14:cfRule><xm:sqref>A1:A4</xm:sqref>\
        </x14:conditionalFormatting>
        """
        return (old, new)
    }

    private static let barCases: [((String, String), [Double], [String])] = [
        (extendedBar("", ("autoMin", nil), ("autoMax", nil)), [0, 25, 50, 100], ["", "0-25", "0-50", "0-100"]),
        (extendedBar("", ("min", nil), ("max", nil)), [50, 75, 100, 100], ["", "0-50", "0-100", "0-100"]),
        (extendedBar("", ("num", "50"), ("num", "90")), [0, 70, 90, 500], ["", "0-50", "0-100", "0-100"]),
        (extendedBar("", ("percentile", "0"), ("formula", "$A$3*2")), [0, 25, 50, 100], ["", "0-25", "0-50", "0-100"]),
        (extendedBar("", ("autoMin", nil), ("autoMax", nil)), [-25, 0, 25, 75], ["x0-25", "", "25-50", "25-100"]),
        (extendedBar("", ("autoMin", nil), ("autoMax", nil)), [-100, -50, -25, 0], ["x0-100", "x50-100", "x75-100", ""]),
        // Above two equal ends, bars are full.
        (extendedBar("", ("num", "0"), ("num", "0")), [-1, 0, 1, 3], ["", "", "0-100", "0-100"]),
        // Without its value in the extension, a threshold comes from the element for Excel 2007.
        (extendedBar("", ("num", nil), ("percent", nil)), [0, 25, 50, 100], ["", "0-25", "0-50", "0-100"]),
        (extendedBar("axisPosition=\"middle\"", ("autoMin", nil), ("autoMax", nil)),
         [-20, -10, 40, 80], ["x0-50", "x25-50", "50-75", "50-100"]),
        (extendedBar("axisPosition=\"none\"", ("min", nil), ("max", nil)), [-50, 0, 25, 50], ["", "0-50", "0-75", "0-100"]),
        (extendedBar("axisPosition=\"none\"", ("min", nil), ("max", nil)), [-20, -10, 0, 20], ["", "x0-25", "0-50", "0-100"]),
        (extendedBar("direction=\"rightToLeft\"", ("autoMin", nil), ("autoMax", nil)),
         [0, 25, 50, 100], ["", "75-100", "50-100", "0-100"]),
        // Excel 2007 keeps bars between 10 and 90 percent, and does not treat negative values differently.
        ((extendedBar("").0, ""), [-10, 0, 10, 30], ["0-10", "0-30", "0-50", "0-90"])
    ]

    @Test("Bars are as long as Excel's", arguments: barCases)
    func barLengths(rule: (String, String), values: [Double], expected: [String]) throws {
        let page = try Fixture(rows: values.map { [.number($0)] }, formats: rule.0, extended: rule.1).page()
        #expect(try Self.bars(page, rows: 4) == expected)
        #expect(page.box("A4")?.text.plainText == SpreadsheetFormat.general(values[3]), "the value stays")
    }

    @Test func looksOfBars() throws {
        func page(_ attributes: String) throws -> OfficePage {
            let rule = Self.extendedBar(attributes, ("autoMin", nil), ("autoMax", nil))
            return try Fixture(rows: [[-1], [1], ["text"], [2]], formats: rule.0, extended: rule.1).page()
        }
        func bar(_ page: OfficePage) throws -> AutoShape {
            let cell = try #require(page.box("A4")).frame
            return try #require(page.shapes(in: cell).first)
        }
        let plain = try page(""), solid = try page("gradient=\"0\" border=\"1\" showValue=\"0\"")
        if case .linearGradient(let stops, _) = try bar(plain).fill {
            #expect(stops.first?.color == .hex("638EC6") && stops.last?.color != .hex("638EC6"))
        } else {
            Issue.record("The bar has no gradient")
        }
        #expect(try bar(plain).stroke == nil)
        #expect(plain.lines.count == 3, "a line between negative and positive bars in every cell with a number")
        #expect(try bar(solid).fill == .hex("638EC6"))
        #expect(try bar(solid).stroke?.color == .hex("638EC6"))
        #expect((1...4).map { solid.box("A\($0)")?.text.plainText } == ["", "", "text", ""], "only numbers are hidden")
    }

    // MARK: - Icons

    private static let red = "D65532", yellow = "EAC282", green = "68A490"

    private static func icons(_ set: String, _ limits: [(String, String, Bool)], attributes: String = "") -> String {
        let stops = limits.map { "<cfvo type=\"\($0.0)\" val=\"\($0.1)\"\($0.2 ? "" : " gte=\"0\"")/>" }.joined()
        return """
        <conditionalFormatting sqref="A1:A5"><cfRule type="iconSet" priority="1"><iconSet iconSet="\(set)" \(attributes)>\(stops)</iconSet>\
        </cfRule></conditionalFormatting>
        """
    }

    /// The colors of the icon in each cell, from the back to the front.
    private static func colors(_ page: OfficePage) throws -> [String] {
        try (1...5).map { row in
            try page.shapes(in: #require(page.box("A\(row)")).frame).compactMap(\.fill.hexString).joined(separator: " ")
        }
    }

    private static let iconCases: [([(String, String, Bool)], String, [String])] = [
        ([("percent", "0", true), ("percent", "33", true), ("percent", "67", true)], "", [red, red, yellow, green, green]),
        ([("percent", "0", true), ("percent", "33", true), ("percent", "67", true)], "reverse=\"1\"", [green, green, yellow, red, red]),
        ([("num", "0", true), ("num", "20", true), ("num", "50", true)], "", [red, yellow, green, green, green]),
        ([("num", "0", true), ("num", "20", false), ("num", "50", false)], "", [red, red, yellow, green, green]),
        ([("percentile", "0", true), ("percentile", "50", true), ("formula", "$A$4", true)], "", [red, red, yellow, green, green])
    ]

    @Test("Icons change at the thresholds of the file", arguments: iconCases)
    func iconThresholds(limits: [(String, String, Bool)], attributes: String, expected: [String]) throws {
        let fixture = Fixture(rows: [[0], [20], [50], [70], [100]], formats: Self.icons("3TrafficLights1", limits, attributes: attributes))
        #expect(try Self.colors(fixture.page()) == expected)
    }

    @Test("Every built-in set has a picture of its own for each step", arguments: [
        "3Arrows", "3ArrowsGray", "3Flags", "3TrafficLights1", "3TrafficLights2", "3Signs", "3Symbols", "3Symbols2", "3Stars", "3Triangles",
        "4Arrows", "4ArrowsGray", "4RedToBlack", "4Rating", "4TrafficLights", "5Arrows", "5ArrowsGray", "5Rating", "5Quarters", "5Boxes"
    ])
    func iconSets(name: String) throws {
        let count = try #require(name.first?.wholeNumberValue)
        let limits = (0..<count).map { ("num", String($0), true) }
        let page = try Fixture(rows: (0..<5).map { [.number(Double($0))] }, formats: Self.icons(name, limits)).page()
        let pictures = try (1...count).map { row in
            try page.shapes(in: #require(page.box("A\(row)")).frame).map { [$0.fill.hexString ?? "", "\($0.customGeometry?.paths ?? [])"] }
        }
        #expect(pictures.allSatisfy { !$0.isEmpty } && Set(pictures).count == count)
    }

    @Test func iconsOfDifferentSetsAndNone() throws {
        let icons = [("NoIcons", 0), ("3Arrows", 0), ("3Signs", 2)]
        let extended = """
        <x14:conditionalFormatting><x14:cfRule type="iconSet" priority="1" id="{B}"><x14:iconSet showValue="0" custom="1">\
        \(["0", "2", "4"].map { "<x14:cfvo type=\"num\"><xm:f>\($0)</xm:f></x14:cfvo>" }.joined())\
        \(icons.map { "<x14:cfIcon iconSet=\"\($0.0)\" iconId=\"\($0.1)\"/>" }.joined())</x14:iconSet></x14:cfRule>\
        <xm:sqref>A1:A5</xm:sqref></x14:conditionalFormatting>
        """
        let page = try Fixture(rows: [[1], [2], [3], [4], [5]], formats: "", extended: extended).page()
        #expect(try Self.colors(page) == ["", Self.red, Self.red, Self.green, Self.green])
        #expect(page.box("A1")?.text.plainText.isEmpty == true)
    }

    @Test func iconWithoutItsValueDoesNotShowTheFormula() throws {
        let limits = [("num", "0", true), ("num", "20", true), ("num", "50", true)]
        var book = try Fixture(rows: [[1]], formats: Self.icons("3Signs", limits, attributes: "showValue=\"0\"")).workbook()
        book.sheets[0][1, 1]?.formula = "1+1"
        book.sheets[0][1, 1]?.value = 2
        #expect(try book.page(at: 0).box("A1")?.text.plainText.isEmpty == true)
    }

    @Test func valueMakesRoomForAnIcon() throws {
        let limits = [("num", "0", true), ("num", "20", true), ("num", "50", true)]
        var fixture = Fixture(rows: [[1], [1], [1], [1], [1]], formats: Self.icons("3Signs", limits))
        fixture.style.alignment = .left
        let page = try fixture.page()
        let box = try #require(page.box("A1")), icon = try #require(page.shapes(in: box.frame).first)
        #expect(box.frame.x.points + box.text.insets.leading.points >= icon.frame.maxX.points)
        #expect(icon.frame.width == icon.frame.height)
    }

}

// MARK: - Rules in the extension, saving and HTML

extension ConditionalFormatTests {

    /// Excel 2010 and later store rules that refer to other sheets here.
    private static let extendedRule = """
    <x14:conditionalFormatting><x14:cfRule type="cellIs" priority="1" operator="equal" id="{C}"><xm:f>Limits!$A$1</xm:f>\
    <x14:dxf><fill><patternFill><bgColor rgb="FF123456"/></patternFill></fill></x14:dxf></x14:cfRule><xm:sqref>A1:A3</xm:sqref>\
    </x14:conditionalFormatting>
    """

    @Test func changingOneRuleKeepsTheOthers() throws {
        let bar = Self.extendedBar("border=\"1\"", ("autoMin", nil), ("num", "Limits!$A$1"))
        let stop = Self.rule("expression", "A1=1", on: "A1:A3", attributes: "stopIfTrue=\"1\"")
        var fixture = Fixture(rows: [[1], [2], [3], [4]], formats: stop + bar.0, extended: bar.1 + Self.extendedRule)
        fixture.others = [Worksheet(name: "Limits", rows: [[2]])]
        var book = try fixture.workbook()
        #expect(book.sheets[0].conditionalFormats.map(\.type) == [.expression, .dataBar, .cellIs])
        book.sheets[0].conditionalFormats[0].style = CellStyle(backgroundColor: "00FF00")
        book.sheets[1].name = "New limits"
        let edited = try book.page(at: 0)
        #expect(edited.cells(filled: "00FF00") == "A1" && edited.cells(filled: "123456") == "A2")

        let saved = try Workbook(data: book.data())
        let page = try saved.page(at: 0)
        #expect(page == edited)
        #expect(try Self.bars(page, rows: 4) == ["", "0-100", "0-100", "0-100"], "the first rule stops the bar of A1")
        #expect(saved.sheets[0].conditionalFormats.map(\.type) == [.expression, .dataBar, .cellIs])
        let copy = try JSONDecoder().decode(Workbook.self, from: JSONEncoder().encode(book))
        #expect(copy.sheets[0].conditionalFormats == book.sheets[0].conditionalFormats)
        book.sheets[0].conditionalFormats = []
        let xml = try OPCPackage(data: book.data()).partData("/xl/worksheets/sheet1.xml")
        #expect(!String(decoding: try #require(xml), as: UTF8.self).contains("cfRule"))
    }

    private static func sheetXML(_ book: Workbook) throws -> String {
        String(decoding: try #require(try OPCPackage(data: book.data()).partData("/xl/worksheets/sheet1.xml")), as: UTF8.self)
    }

    private static func json(_ book: Workbook) throws -> Workbook {
        try JSONDecoder().decode(Workbook.self, from: JSONEncoder().encode(book))
    }

    /// Every edit that the public properties allow.
    private static let edits: [(String, @Sendable (inout ConditionalFormatRule) throws -> Void)] = [
        ("ranges", { $0.ranges = [try CellRange("C1:C2")] }), ("type", { $0.type = .uniqueValues }), ("priority", { $0.priority = 77 }),
        ("operator", { $0.operator = .notEqual }), ("formulas", { $0.formulas = ["9"] }), ("text", { $0.text = "z" }),
        ("rank", { $0.rank = 3 }), ("isPercent", { $0.isPercent.toggle() }), ("isBottom", { $0.isBottom.toggle() }),
        ("style", { $0.style = CellStyle(isItalic: true) }), ("a color", { $0.style?.backgroundColor = "ABCDEF" }),
        ("colorScaleColors", { $0.colorScaleColors = ["111111", "222222"] })
    ]
    private static let editedProperties = edits.map { $0.0 }

    /// Rules with everything that has no property: colors of the theme and the palette, unknown extensions, attributes without
    /// an effect and additions in x14. The writer would generate none of them like this.
    private static let peculiarFormats = """
    <conditionalFormatting sqref="A1:A3"><cfRule type="expression" dxfId="8" priority="1" rank="0" text=""><formula>A1=2</formula>\
    <formula/>\
    <extLst><ext uri="{DBDA5102-25F7-4EB0-B050-B040F90D465A}"><r:metadata xmlns:r="urn:example:cf" value="kept"/></ext></extLst></cfRule>\
    <cfRule type="colorScale" priority="2"><colorScale><cfvo type="min" val="0"/><cfvo type="max" val="0"/><color theme="4" tint="0.5"/>\
    <color indexed="2"/></colorScale></cfRule></conditionalFormatting>\
    <conditionalFormatting sqref="B1:B3"><cfRule type="dataBar" priority="3"><dataBar><cfvo type="min"/><cfvo type="max"/>\
    <color theme="5"/></dataBar><extLst>\(link)</extLst>\
    </cfRule></conditionalFormatting>
    """
    private static let peculiarExtended = extendedBar("", ("autoMin", nil), ("autoMax", nil)).1
        .replacingOccurrences(of: "A1:A4", with: "B1:B3").replacingOccurrences(of: "rgb=\"FFFF0000\"", with: "theme=\"6\"") + """
    <x14:conditionalFormatting><x14:cfRule type="containsText" priority="4" text="a" id="{T}"><xm:f>TRUE</xm:f><xm:f>$B$1</xm:f>\
    <x14:dxf><font><color theme="7"/></font></x14:dxf></x14:cfRule><xm:sqref>A1:A3</xm:sqref></x14:conditionalFormatting>
    """

    private static func rules(_ xml: String) -> [String] {
        xml.matches(of: /<(x14:)?cfRule\b[^>]*?(\/>|>.*?<\/(x14:)?cfRule>)/).map { String($0.output.0) }
    }

    @Test("An edit changes its own rule and leaves the XML of all others", arguments: editedProperties)
    func untouchedRulesStayAsTheyAre(property: String) throws {
        let edit = try #require(Self.edits.first { $0.0 == property }).1
        let fixture = Fixture(rows: [[1, 1], [2, 2], [3, 3]], formats: Self.peculiarFormats, extended: Self.peculiarExtended)
        var book = try fixture.workbook()
        book.sheets[0]["D9"] = 1 // An unchanged file is not written anew.
        let before = Self.rules(try Self.sheetXML(book))
        #expect(before.count == 5)
        for (index, own) in [[0], [1], [2, 3], [4]].enumerated() {
            var copy = book
            try edit(&copy.sheets[0].conditionalFormats[index])
            let after = Self.rules(try Self.sheetXML(copy))
            for (place, rule) in before.enumerated() where !own.contains(place) {
                #expect(after.contains(rule), "\(property) of rule \(index)")
            }
            #expect(after.count <= before.count)
        }
        var copy = book
        copy.sheets[0].conditionalFormats.append(ConditionalFormatRule(ranges: [try CellRange("C1:C1")], type: .blanks, priority: 9))
        let added = Self.rules(try Self.sheetXML(copy))
        #expect(before.allSatisfy(added.contains) && added.count == 6)
    }

    @Test func editKeepsWhatItDoesNotConcern() throws {
        let fixture = Fixture(rows: [[1, 1], [2, 2], [3, 3]], formats: Self.peculiarFormats, extended: Self.peculiarExtended)
        var book = try fixture.workbook()
        #expect(book.sheets[0].conditionalFormats.map(\.priority) == [1, 2, 3, 4])
        for index in 0..<4 { book.sheets[0].conditionalFormats[index].priority += 10 }
        book.sheets[0].conditionalFormats[1].colorScaleColors[0] = "00FF00"
        book.sheets[0].conditionalFormats[3].style?.isBold = true
        let rules = Self.rules(try Self.sheetXML(book))
        #expect(rules[0].contains("priority=\"11\" rank=\"0\" text=\"\"") && rules[0].contains("urn:example:cf"))
        #expect(rules[1].contains("<color rgb=\"FF00FF00\"/><color indexed=\"2\"/>"))
        #expect(rules[2].contains("priority=\"13\"") && rules[2].contains("<color theme=\"5\"/>"))
        #expect(rules[3].contains("<x14:negativeFillColor theme=\"6\"/>"))
        #expect(rules[4].contains("<x14:dxf><font><b/><color theme=\"7\"/></font></x14:dxf>"))
        #expect(rules[4].contains("priority=\"14\"") && !rules[4].contains("operator"), "x14 has operators only for cellIs")

        // The look of a rule in the main part keeps its theme colors as well.
        book.sheets[0].conditionalFormats[0].style?.isBold = true
        let styles = String(decoding: try #require(try OPCPackage(data: book.data()).partData("/xl/styles.xml")), as: UTF8.self)
        #expect(styles.contains(
            "<dxf><font><b/><color theme=\"4\"/></font><fill><patternFill><bgColor theme=\"5\"/></patternFill></fill></dxf>"
        ))
    }

    /// Prefixes are a matter of the file: `s` is SpreadsheetML here, `e` is known only to one element, and `x` is x14.
    @Test func rulesWithOtherPrefixesCanBeMoved() throws {
        let main = """
        <s:conditionalFormatting xmlns:s="http://schemas.openxmlformats.org/spreadsheetml/2006/main" sqref="A1:A3">\
        <s:cfRule type="expression" dxfId="0" priority="1"><s:formula>TRUE</s:formula></s:cfRule></s:conditionalFormatting>
        """
        let extended = """
        <x:conditionalFormatting xmlns:x="http://schemas.microsoft.com/office/spreadsheetml/2009/9/main">\
        <x:cfRule type="expression" priority="2"><xm:f>TRUE</xm:f><x:dxf><fill><patternFill><bgColor rgb="FF123456"/></patternFill></fill>\
        </x:dxf></x:cfRule><e:sqref xmlns:e="http://schemas.microsoft.com/office/excel/2006/main">B1:B3</e:sqref></x:conditionalFormatting>
        """
        var book = try Fixture(rows: [[1, 1, 1, 1], [2, 2, 2, 2], [3, 3, 3, 3]], formats: main, extended: extended).workbook()
        book.sheets[0].conditionalFormats[0].ranges = [try CellRange("C1:C2")]
        book.sheets[0].conditionalFormats[1].ranges = [try CellRange("D2:D3")]
        let xml = try Self.sheetXML(book)
        #expect(xml.contains("<conditionalFormatting sqref=\"C1:C2\"><cfRule type=\"expression\" dxfId=\"0\" priority=\"1\"><formula>TRUE"))
        #expect(xml.contains("<x14:cfRule type=\"expression\" priority=\"2\"><xm:f>TRUE") && xml.contains("<xm:sqref>D2:D3</xm:sqref>"))
        let page = try Workbook(data: book.data()).page(at: 0)
        #expect(page.cells(filled: "00FF00") == "C1 C2" && page.cells(filled: "123456") == "D2 D3")
    }

    @Test func metadataStaysInItsWorkbook() throws {
        func book(_ metadata: String) throws -> Workbook {
            let rule = Self.rule("expression", "TRUE", on: "A1:A1").replacingOccurrences(of: "</cfRule>", with: """
            <extLst><ext uri="{DBDA5102-25F7-4EB0-B050-B040F90D465A}"><r:metadata xmlns:r="urn:example:cf" value="\(metadata)"/></ext>\
            </extLst></cfRule>
            """)
            return try Fixture(rows: [[1]], formats: rule).workbook()
        }
        let first = try book("first")
        var second = try book("second")
        #expect(first.sheets[0].conditionalFormats == second.sheets[0].conditionalFormats, "nothing that has a property differs")
        second.sheets[0].conditionalFormats = first.sheets[0].conditionalFormats
        #expect(try !Self.sheetXML(second).contains("urn:example:cf"), "neither the foreign metadata nor that of the replaced rule")

        // Within a workbook, a copy brings its metadata, although it equals the rule that it replaces.
        var own = try Fixture(rows: [[1]], formats: ["1", "2"].map { number in
            Self.rule("expression", "TRUE", on: "A1:A1", priority: 1).replacingOccurrences(
                of: "</cfRule>", with: "<extLst><ext uri=\"{E}\"><m xmlns=\"urn:m\">\(number)</m></ext></extLst></cfRule>"
            )
        }.joined()).workbook()
        own.sheets[0].conditionalFormats[1] = own.sheets[0].conditionalFormats[0]
        let xml = try Self.sheetXML(own)
        #expect(xml.components(separatedBy: "<m xmlns=\"urn:m\">1</m>").count == 3 && !xml.contains(">2</m>"))
    }

    /// A bar can name an addition that its file does not have. It must not get that of a bar elsewhere.
    @Test func barWithoutItsAdditionFindsNoOther() throws {
        let bar = Self.extendedBar("", ("autoMin", nil), ("autoMax", nil))
        let active = bar.1.replacingOccurrences(of: "id=\"{A}\">", with: "activePresent=\"1\" id=\"{A}\"><xm:f>A1&gt;1</xm:f>")
        var target = try Fixture(rows: [[1, 1], [2, 2]], formats: bar.0, extended: active).workbook()
        var orphan = try Fixture(rows: [[1]], formats: bar.0).workbook().sheets[0].conditionalFormats[0]
        (orphan.ranges, orphan.priority) = ([try CellRange("B1:B2")], 2)
        target.sheets[0].conditionalFormats.append(orphan)
        for book in [target, try Workbook(data: target.data())] {
            let looks = ConditionalFormatEvaluator(book, palette: []).looks(ofSheetAt: 0)
            #expect(looks.filter { $0.value.bar != nil }.keys.map(\.description).sorted() == ["A2", "B1", "B2"])
        }
    }

    @Test(stopsSlowRules) func manyRulesInOneElementAreWrittenQuickly() throws {
        let rules = (1...20_000).map { "<cfRule type=\"expression\" priority=\"\($0)\"><formula>A1=\($0)</formula></cfRule>" }.joined()
        let formats = "<conditionalFormatting sqref=\"A1:A2\">\(rules)</conditionalFormatting>"
        var book = try Fixture(rows: [[1], [2]], formats: formats).workbook()
        book.sheets[0].conditionalFormats[0].priority = 30_000
        #expect(try Workbook(data: book.data()).sheets[0].conditionalFormats == book.sheets[0].conditionalFormats)
    }

    @Test func colorsOfThePaletteOfTheWorkbook() throws {
        var fixture = Fixture(rows: [[1, 1], [2, 2], [3, 3]], formats: Self.peculiarFormats)
        fixture.palette = "<colors><indexedColors>"
            + (0..<64).map { "<rgbColor rgb=\"FF\($0 == 2 ? "123456" : "000000")\"/>" }.joined() + "</indexedColors></colors>"
        let book = try fixture.workbook()
        let looks = ConditionalFormatEvaluator(book, palette: []).looks(ofSheetAt: 0)
        #expect(looks[try CellAddress("A3")]?.fill?.hexString == "123456")
        #expect(try Self.sheetXML(Workbook(sheets: book.sheets)).contains("<color rgb=\"FF123456\"/>"))
    }

    @Test func barsWithTheSameIdStayTwoBars() throws {
        func book(_ condition: String) throws -> Workbook {
            let bar = Self.extendedBar("", ("autoMin", nil), ("autoMax", nil))
            let extended = bar.1.replacingOccurrences(of: "id=\"{A}\">", with: "activePresent=\"1\" id=\"{A}\"><xm:f>\(condition)</xm:f>")
            var fixture = Fixture(rows: [[1, 1], [2, 2], [3, 3]], formats: bar.0, extended: extended)
            fixture.others = [Worksheet(name: "Limits", rows: [[1]])]
            return try fixture.workbook()
        }
        var target = try book("A1&gt;Limits!$A$1")
        var rule = try book("A1&lt;=Limits!$A$1").sheets[0].conditionalFormats[0]
        (rule.priority, rule.ranges) = (2, [try CellRange("B1:B3")])
        target.sheets[0].conditionalFormats.append(rule)
        for copy in [target, try Workbook(data: target.data())] {
            let looks = ConditionalFormatEvaluator(copy, palette: []).looks(ofSheetAt: 0)
            #expect(looks.filter { $0.value.bar != nil }.keys.map(\.description).sorted() == ["A2", "A3", "B1"])
        }
        let xml = try Self.sheetXML(target)
        #expect(xml.components(separatedBy: "{A}").count == 3, "the first pair keeps its id")
        #expect(try xml == Self.sheetXML(target), "the new id is the same every time")
    }

    @Test func barStopsLaterRules() throws {
        let bar = Self.extendedBar("", ("autoMin", nil), ("autoMax", nil)).1.replacingOccurrences(
            of: "id=\"{A}\">", with: "priority=\"1\" stopIfTrue=\"1\" activePresent=\"1\"><xm:f>A1&gt;1</xm:f>"
        )
        let later = Self.rule("expression", "TRUE", on: "A1:A3", priority: 2)
        #expect(try Fixture(rows: [[1], [2], [3]], formats: later, extended: bar).page().cells(filled: "00FF00") == "A1")
    }

    @Test func newTypeAndNewStyleLeaveNothingBehind() throws {
        let gradient = Self.rule("expression", "TRUE", on: "A1:A3", dxf: 4)
        var fixture = Fixture(rows: [[1], [2], [3]], formats: gradient, extended: Self.extendedRule)
        fixture.others = [Worksheet(name: "Limits", rows: [[2]])]
        var book = try fixture.workbook()
        book.sheets[0].conditionalFormats[1].type = .expression
        book.sheets[0].conditionalFormats[1].formulas = ["TRUE"]
        #expect(try !Self.sheetXML(book).contains("operator"))
        for var copy in [book, try Self.json(book)] {
            #expect(try copy.page(at: 0).box("A1")?.fill != OfficeFillStyle.none)
            copy.sheets[0].conditionalFormats[0].style = CellStyle(isItalic: true)
            copy.sheets[0].conditionalFormats.removeLast()
            #expect(try Workbook(data: copy.data()).page(at: 0).box("A1")?.fill == OfficeFillStyle.none)
        }
    }

    @Test func validateLooksOnlyAtRulesThatAreLeft() throws {
        var fixture = Fixture(rows: [[1]], formats: "", extended: Self.extendedRule)
        fixture.others = [Worksheet(name: "Limits", rows: [[2]])]
        var book = try fixture.workbook()
        book.sheets.removeLast()
        #expect(book.validate().issues.map(\.code) == ["XLSX_MISSING_SHEET_REFERENCE"])
        book.sheets[0].conditionalFormats = []
        #expect(book.validate().issues.isEmpty)
    }

    @Test func rulesOfPivotTablesStayMarked() throws {
        let rule = Self.rule("cellIs", "2", on: "A1:A3", attributes: "operator=\"equal\"")
        let marked = rule.replacingOccurrences(of: "<conditionalFormatting ", with: "<conditionalFormatting pivot=\"1\" ")
        let extended = Self.extendedRule
            .replacingOccurrences(of: "<x14:conditionalFormatting>", with: "<x14:conditionalFormatting pivot=\"1\">")
            .replacingOccurrences(of: "priority=\"1\"", with: "priority=\"2\"")
        var fixture = Fixture(rows: [[1], [2], [3]], formats: marked, extended: extended)
        fixture.others = [Worksheet(name: "Limits", rows: [[3]])]
        var book = try fixture.workbook()
        let own = ConditionalFormatRule(ranges: [try CellRange("B1:B2")], type: .blanks, priority: 3)
        book.sheets[0].conditionalFormats.append(own)
        for copy in [book, try Self.json(book)] {
            let xml = try Self.sheetXML(copy)
            #expect(xml.contains("<conditionalFormatting pivot=\"1\" sqref=\"A1:A3\"><cfRule type=\"cellIs\""))
            #expect(xml.contains("<x14:conditionalFormatting pivot=\"1\"><x14:cfRule type=\"cellIs\" priority=\"2\""))
            #expect(xml.contains("<conditionalFormatting sqref=\"B1:B2\"><cfRule type=\"containsBlanks\" priority=\"3\""))
        }
    }

    /// What `CellStyle` has no property for: bold text turned off, a gradient, no fill and a pattern.
    @Test func looksBeyondCellStyleSurviveCopiesAndJSON() throws {
        let rules = [("A1", 2, 1), ("A1", 6, 2), ("A2", 4, 3), ("A3", 5, 4), ("A4", 7, 5)]
            .map { Self.rule("expression", "TRUE", on: $0.0, dxf: $0.1, priority: $0.2) }.joined()
        let book = try Fixture(rows: [[1], [2], [3], [4]], formats: rules).workbook()
        let json = try Self.json(book)
        let copies = [book, json, Workbook(sheets: book.sheets), try Workbook(data: Workbook(sheets: book.sheets).data()),
                      try Workbook(data: json.data())]
        for copy in copies {
            let page = try copy.page(at: 0)
            let style = page.box("A1")?.text.paragraphs.first?.runs.first?.style
            #expect(style?.isBold == false, "the first rule turns off what the second turns on")
            #expect(page.box("A2")?.fill == .linearGradient(
                stops: [GradientStop(position: 0, color: .white), GradientStop(position: 1, color: .hex("00FFFF"))], angleDegrees: 0
            ))
            #expect(page.box("A3")?.fill == OfficeFillStyle.none)
            #expect(page.box("A4")?.fill == .hex("FF8080"), "half of the red pattern on white")
            #expect(copy.sheets[0].conditionalFormats == book.sheets[0].conditionalFormats)
        }
        #expect(book.sheets[0].conditionalFormats[2].format != book.sheets[0].conditionalFormats[3].format)

        // A new color keeps the rest of the look.
        var edited = json
        edited.sheets[0].conditionalFormats[0].style?.backgroundColor = "00FF00"
        let page = try Workbook(data: edited.data()).page(at: 0)
        #expect(page.cells(filled: "00FF00") == "A1")
        #expect(page.box("A1")?.text.paragraphs.first?.runs.first?.style.isBold == false)
        // A look from elsewhere replaces all of it.
        edited = book
        edited.sheets[0].conditionalFormats[2].style = CellStyle(isItalic: true)
        #expect(try edited.page(at: 0).box("A2")?.fill == OfficeFillStyle.none)
    }

    @Test func bordersMadeInCodeKeepTheOtherSides() throws {
        var sheet = Worksheet(name: "Data")
        sheet["A1"] = Cell(1, style: CellStyle(borders: CellBorders(top: CellBorderEdge(style: .thick))))
        let bottom = CellStyle(borders: CellBorders(bottom: CellBorderEdge(style: .thin, color: .hex("0000FF"))))
        sheet.conditionalFormats = [
            ConditionalFormatRule(ranges: [try CellRange("A1:A1")], type: .expression, formulas: ["TRUE"], style: bottom)
        ]
        let saved = try Workbook(data: Workbook(sheets: [sheet]).data())
        #expect(saved.sheets[0].conditionalFormats == sheet.conditionalFormats)
        #expect(try saved.page(at: 0).lines.count == 2)
    }

    // [MS-XLSX] 2.6.27: a priority makes a rule independent, whatever its id says.
    @Test func ruleWithItsOwnPriorityIsIndependent() throws {
        let bar = Self.extendedBar("gradient=\"0\"", ("num", "0"), ("num", "4"))
        func types(_ extended: String, formats: String = bar.0) throws -> (rules: [Bool], xml: String) {
            var book = try Fixture(rows: [[1], [2], [3], [4]], formats: formats, extended: extended).workbook()
            let rules = book.sheets[0].conditionalFormats.map { $0.details?.isExtended == true }
            book.sheets[0].conditionalFormats.append(ConditionalFormatRule(ranges: [try CellRange("C1:C2")], type: .blanks, priority: 9))
            return (rules, try Self.sheetXML(book))
        }
        let linked = try types(bar.1)
        #expect(linked.rules == [false])
        #expect(linked.xml.contains("<x14:cfRule type=\"dataBar\" id=\"{A}\">") && linked.xml.contains("<x14:id>{A}</x14:id>"))

        let independent = try types(bar.1.replacingOccurrences(of: "id=\"{A}\"", with: "priority=\"2\" id=\"{A}\""))
        #expect(independent.rules == [false, true])
        #expect(independent.xml.contains("<x14:cfRule type=\"dataBar\" priority=\"2\" id=\"{A}\">"))

        let orphan = try types(bar.1, formats: "")
        #expect(orphan.rules.isEmpty && !orphan.xml.contains("dataBar"), "it says something about a rule that does not exist")
        #expect(try Self.bars(Fixture(rows: [[1]], formats: "", extended: bar.1).page(), rows: 1) == [""])
    }

    @Test func newTypeForgetsTheOldOne() throws {
        let bar = Self.extendedBar("gradient=\"0\"", ("num", "0"), ("num", "4"))
        var book = try Fixture(rows: [[1], [2], [3], [4]], formats: bar.0, extended: bar.1).workbook()
        book.sheets[0].conditionalFormats[0].type = .iconSet
        let xml = try Self.sheetXML(book)
        #expect(xml.contains("""
        <cfRule type="iconSet" priority="1"><iconSet><cfvo type="percent" val="0"/><cfvo type="percent" val="33"/>\
        <cfvo type="percent" val="67"/></iconSet></cfRule>
        """))
        #expect(!xml.contains("dataBar") && !xml.contains("x14:cfRule"))
        let page = try Workbook(data: book.data()).page(at: 0)
        #expect(try page.shapes(in: #require(page.box("A4")).frame).map(\.fill.hexString) == [Self.green])
    }

    @Test("A formula of the extension decides where a graphic appears", arguments: ["dataBar", "iconSet", "colorScale"])
    func activeFormula(type: String) throws {
        let content = switch type {
        case "dataBar": "<x14:dataBar gradient=\"0\"><x14:cfvo type=\"min\"/><x14:cfvo type=\"max\"/></x14:dataBar>"
        case "iconSet":
            "<x14:iconSet>" + [0, 2, 4].map { "<x14:cfvo type=\"num\"><xm:f>\($0)</xm:f></x14:cfvo>" }.joined() + "</x14:iconSet>"
        default:
            """
            <x14:colorScale><x14:cfvo type="min"/><x14:cfvo type="max"/><x14:color rgb="FF00FF00"/><x14:color rgb="FF00FF00"/>\
            </x14:colorScale>
            """
        }
        let extended = """
        <x14:conditionalFormatting><x14:cfRule type="\(type)" priority="1" activePresent="1" id="{D}"><xm:f>A1&gt;Limits!$A$1</xm:f>\
        \(content)</x14:cfRule><xm:sqref>A1:A3</xm:sqref></x14:conditionalFormatting>
        """
        var fixture = Fixture(rows: [[1], [2], [3]], formats: "", extended: extended)
        fixture.others = [Worksheet(name: "Limits", rows: [[1]])]
        var book = try fixture.workbook()
        book.sheets[1].name = "Other"
        book.sheets[0].conditionalFormats[0].priority = 5
        let xml = try Self.sheetXML(book)
        #expect(xml.contains("<x14:cfRule type=\"\(type)\" priority=\"5\" activePresent=\"1\" id=\"{D}\"><xm:f>A1&gt;Other!$A$1</xm:f>"))
        for copy in [book, try Self.json(book), try Workbook(data: book.data())] {
            let page = try copy.page(at: 0)
            let marked = try (1...3).map { row in
                let box = try #require(page.box("A\(row)"))
                return !page.shapes(in: box.frame).isEmpty || box.fill == .hex("00FF00")
            }
            #expect(marked == [false, true, true])
        }
    }

    @Test func barsKeepTheirColorsInAnotherWorkbook() throws {
        var bar = Self.extendedBar("gradient=\"0\"", ("autoMin", nil), ("autoMax", nil))
        bar.0 = bar.0.replacingOccurrences(of: "rgb=\"FF638EC6\"", with: "theme=\"4\"")
        func color(_ book: Workbook) throws -> OfficeFillStyle? {
            let page = try book.page(at: 0)
            return try page.shapes(in: #require(page.box("A1")).frame).first?.fill
        }
        let book = try Fixture(rows: [[1]], formats: bar.0, extended: bar.1).workbook()
        #expect(try color(book) == .hex("156082"))
        var package = try OPCPackage(data: Workbook(sheets: book.sheets).data())
        let theme = String(decoding: try #require(package.partData("/xl/theme/theme1.xml")), as: UTF8.self)
        package.setBinaryPart("/xl/theme/theme1.xml", data: Data(theme.replacingOccurrences(of: "156082", with: "ABCDEF").utf8))
        #expect(try color(Workbook(data: package.serialize())) == .hex("156082"))
    }

    @Test func rulesMadeInCodeHaveTheUsualLook() throws {
        var sheet = Worksheet(name: "Data", rows: [[1, 1], [2, 2], [3, 3]])
        sheet.conditionalFormats = [
            ConditionalFormatRule(ranges: [try CellRange("A1:A3")], type: .dataBar),
            ConditionalFormatRule(ranges: [try CellRange("B1:B3")], type: .iconSet, priority: 2)
        ]
        let book = Workbook(sheets: [sheet])
        let page = try book.page(at: 0)
        #expect(try Self.bars(page, rows: 3) == ["0-10", "0-50", "0-90"])
        #expect(try page.shapes(in: #require(page.box("B3")).frame).map(\.fill.hexString) == [Self.green])
        let saved = try Workbook(data: book.data()).page(at: 0)
        #expect(try Self.bars(saved, rows: 3) == Self.bars(page, rows: 3))
        #expect(try saved.shapes(in: #require(saved.box("B3")).frame).map(\.fill.hexString) == [Self.green])
    }

    @Test func htmlShowsConditionalFormats() throws {
        let rules = Self.rule("cellIs", "1", on: "A1:A5", attributes: "operator=\"equal\"")
            + Self.icons("3Signs", [("num", "0", true), ("num", "2", true), ("num", "9", true)])
        let html = try Fixture(rows: [[1], [2], ["<x>"]], formats: rules).workbook().html()
        let icon = "<svg width=\"1em\" height=\"1em\"><use href=\"#icon-3Signs-0\"/></svg>"
        #expect(html.contains("<td style=\"background-color:#00FF00\">\(icon) 1</td>"))
        #expect(html.contains("<symbol id=\"icon-3Signs-1\"") && html.contains("<td>&lt;x&gt;</td>"))
    }

    @Test func htmlOfSparseSheetsKeepsValuesAndBars() throws {
        var book = try Fixture(rows: [[1], [2]], formats: Self.extendedBar("").0).workbook()
        book.sheets[0]["B500001"] = 8
        let html = try book.html()
        #expect(html.contains("<tr><td>A2</td><td style=\"background-image:linear-gradient("))
        #expect(html.contains(">2</td></tr>") && html.contains("<tr><td>B500001</td><td>8</td></tr>"))
    }

}

// MARK: - Limits

extension ConditionalFormatTests {

    private static func evaluator(
        _ formula: String, rows: Int, limits: ConditionalFormatEvaluator.Limits
    ) throws -> ConditionalFormatEvaluator {
        // All cells have the same number, so an index gives them all as candidates.
        var sheet = Worksheet(name: "Data", rows: Array(repeating: [7], count: rows))
        let range = try CellRange("A1:A\(rows)")
        sheet.conditionalFormats = [
            ConditionalFormatRule(ranges: [range], type: .expression, formulas: [formula], style: CellStyle(backgroundColor: "00FF00")),
            ConditionalFormatRule(ranges: [range], type: .top10, priority: 2, style: CellStyle(isBold: true))
        ]
        return ConditionalFormatEvaluator(Workbook(sheets: [sheet]), palette: [], limits: limits)
    }

    @Test func ruleBeyondTheNumberOfCellsIsLeftOut() throws {
        // For each rule, 1 for its range and 4 for the cells.
        for (tests, bold) in [(10, 4), (9, 0)] {
            let evaluator = try Self.evaluator("TRUE", rows: 4, limits: .init(tests: tests))
            let looks = evaluator.looks(ofSheetAt: 0).values
            #expect(looks.filter { $0.fill != nil }.count == 4 && looks.filter { $0.isBold == true }.count == bold)
            #expect(evaluator.incompleteSheets == (bold == 0 ? [0] : []))
        }
    }

    /// 400 cells that each go through those above them read 80,200 cells. An index alone takes far less.
    @Test("Formulas stop at the limit for their work, everywhere or nowhere", arguments: [
        ("SUM($A$1:$A1)>0", true), ("SUMIF($A$1:$A1,$A1)>0", true), ("COUNTIFS($A$1:$A1,$A1,$A$1:$A1,$A1)>0", true),
        ("COUNTIF($A$1:$A1,\">\"&($A1-1))>0", true), ("COUNTIF($A$1:$A1,$A1)>0", false)
    ])
    func workLimit(formula: String, isQuadratic: Bool) throws {
        func shown(_ work: Int) throws -> Int {
            let evaluator = try Self.evaluator(formula, rows: 400, limits: .init(work: work))
            let looks = evaluator.looks(ofSheetAt: 0).values
            let filled = looks.filter { $0.fill != nil }.count
            #expect(evaluator.incompleteSheets == (filled == 0 ? [0] : []))
            #expect(looks.filter { $0.isBold == true }.count == 400, "a rule without a formula needs no work")
            return filled
        }
        #expect(try shown(80_000) == (isQuadratic ? 0 : 400))
        #expect(try shown(400_000) == 400)
        #expect(try shown(1_000) == 0)
    }

    @Test func overlappingRangesStopBeforeTheyAreListed() throws {
        var sheet = Worksheet(name: "Data")
        for row in 1...1000 { sheet[row, 1] = 1 }
        // Together 10 billion cells.
        let ranges = Array(repeating: try CellRange("A1:A1000"), count: 10_000_000 / 1000)
        sheet.conditionalFormats = (1...1000).map {
            ConditionalFormatRule(ranges: ranges, type: .notBlanks, priority: $0, style: CellStyle(isBold: true))
        }
        let evaluator = ConditionalFormatEvaluator(Workbook(sheets: [sheet]), palette: [], limits: .init(tests: 100_000))
        #expect(evaluator.looks(ofSheetAt: 0).isEmpty && evaluator.incompleteSheets == [0])
    }

    /// A formula too deep for a small stack is calculated a second time, which must not count twice.
    @Test func secondAttemptCountsOnce() throws {
        var sheet = Worksheet(name: "Data", rows: [[1], [1]])
        let deep = String(repeating: "IF(TRUE,", count: 60) + "SUM($A$1:$A1)>0" + String(repeating: ")", count: 60)
        sheet.conditionalFormats = [ConditionalFormatRule(
            ranges: [try CellRange("A1:A2")], type: .expression, formulas: [deep], style: CellStyle(backgroundColor: "00FF00")
        )]
        let evaluator = ConditionalFormatEvaluator(Workbook(sheets: [sheet]), palette: [], limits: .init(tests: 3))
        #expect(evaluator.looks(ofSheetAt: 0).count == 2 && evaluator.incompleteSheets.isEmpty)
    }

    @Test func validateNamesSheetsWithMissingFormats() throws {
        var sheet = Worksheet(name: "Slow")
        // Together the rules paint more than 200,000 cells that are not stored.
        sheet[900, 300] = 1
        sheet.conditionalFormats = try ["A1:CV900", "CW1:GR900", "GS1:KN900"].enumerated().map { index, range in
            ConditionalFormatRule(
                ranges: [try CellRange(range)], type: .expression, priority: index + 1, formulas: ["TRUE"],
                style: CellStyle(backgroundColor: "00FF00")
            )
        }
        let issues = Workbook(sheets: [Worksheet(name: "Fine", rows: [[1]]), sheet]).validate().issues
        #expect(issues.map(\.code) == ["XLSX_CONDITIONAL_FORMATS_NOT_SHOWN"])
        #expect(issues.first?.location == .sheet(1, name: "Slow") && issues.first?.severity == .warning)
    }

    // MARK: - Large sheets

    /// Each formula names all cells. Going through them for every cell would take minutes.
    @Test("Rules for many cells are fast", stopsSlowRules, arguments: [
        "SUMIF($A$1:$A1,$A1)&gt;25000", "COUNTIFS($A$1:$A1,$A1,$A$1:$A1,$A1)*A1&gt;25000",
        "A1&gt;AVERAGE($A$1:$A$50000)", "A1&gt;SUM(Data!$A:$A)/COUNT(All)", "COUNTIF($A$1:$A$50000,A1)+(A1&gt;25000)&gt;1"
    ])
    func largeSheet(formula: String) throws {
        var sheet = Worksheet(name: "Data")
        sheet.cells.reserveCapacity(50_000)
        for row in 1...50_000 { sheet[row, 1] = Cell(.number(Double(row))) }
        let text = formula.replacingOccurrences(of: "&gt;", with: ">")
        sheet.conditionalFormats = [ConditionalFormatRule(
            ranges: [try CellRange("A1:A50000")], type: .expression, formulas: [text], style: CellStyle(backgroundColor: "00FF00")
        )]
        let book = Workbook(sheets: [sheet], definedNames: ["All": "Data!$A$1:$A$50000"])
        let looks = ConditionalFormatEvaluator(book, palette: []).looks(ofSheetAt: 0)
        #expect(looks.count == 25_000 && looks.keys.allSatisfy { $0.row > 25_000 })
    }
}

// MARK: - Fixture

private struct Fixture {
    var rows: [[CellValue]]
    /// What stands after the cells of the sheet.
    var formats: String
    /// Rules of the extension for newer versions of Excel.
    var extended = ""
    var others: [Worksheet] = []
    var names: [String: String] = [:]
    /// Of all cells.
    var style = CellStyle()
    /// The `colors` element of the styles.
    var palette = ""

    private static let dxfs = """
    <dxfs count="9"><dxf><fill><patternFill><bgColor rgb="FF00FF00"/></patternFill></fill></dxf>\
    <dxf><font><b/><color rgb="FFFF0000"/></font><numFmt numFmtId="4" formatCode="#,##0.00"/>\
    <fill><patternFill><bgColor rgb="FF0000FF"/></patternFill></fill></dxf><dxf><font><b val="0"/></font></dxf>\
    <dxf><border><top/><bottom style="thin"><color rgb="FF0000FF"/></bottom></border></dxf>\
    <dxf><fill><gradientFill><stop position="0"><color rgb="FFFFFFFF"/></stop><stop position="1"><color rgb="FF00FFFF"/></stop>\
    </gradientFill></fill></dxf><dxf><fill><patternFill patternType="none"/></fill></dxf><dxf><font><b/></font></dxf>\
    <dxf><fill><patternFill patternType="mediumGray"><fgColor rgb="FFFF0000"/></patternFill></fill></dxf>\
    <dxf><font><color theme="4"/></font><fill><patternFill><bgColor theme="5"/></patternFill></fill></dxf></dxfs>
    """

    func workbook() throws -> Workbook {
        var sheet = Worksheet(name: "Data")
        for (row, values) in rows.enumerated() {
            for (column, value) in values.enumerated() where value != .blank || style != CellStyle() {
                sheet[row + 1, column + 1] = Cell(value, style: style)
            }
        }
        var package = try OPCPackage(data: Workbook(sheets: [sheet] + others, definedNames: names).data())
        func edit(_ path: String, _ change: (String) -> String) throws {
            let text = String(decoding: try #require(package.partData(path)), as: UTF8.self)
            package.setBinaryPart(path, data: Data(change(text).utf8))
        }
        let extensions = extended.isEmpty ? "" : """
        <extLst><ext uri="{78C0D931-6437-407d-A8EE-F0AAD7539E65}"><x14:conditionalFormattings>\(extended)</x14:conditionalFormattings>\
        </ext></extLst>
        """
        try edit("/xl/worksheets/sheet1.xml") { xml in
            let main = "xmlns=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\""
            let others = """
            xmlns:x14="http://schemas.microsoft.com/office/spreadsheetml/2009/9/main" \
            xmlns:xm="http://schemas.microsoft.com/office/excel/2006/main"
            """
            return xml.replacingOccurrences(of: main, with: main + " " + others)
                .replacingOccurrences(of: "</sheetData>", with: "</sheetData>" + formats)
                .replacingOccurrences(of: "</worksheet>", with: extensions + "</worksheet>")
        }
        try edit("/xl/styles.xml") { xml in
            let start = xml.range(of: "<dxfs")?.lowerBound ?? xml.range(of: "<tableStyles")?.lowerBound
                ?? xml.range(of: "</styleSheet>")?.lowerBound ?? xml.endIndex
            return (xml[..<start] + Self.dxfs + xml[start...]).replacingOccurrences(of: "</styleSheet>", with: palette + "</styleSheet>")
        }
        return try Workbook(data: package.serialize())
    }

    func page(on day: Date = Date()) throws -> OfficePage {
        try SheetPrintClock.$fixed.withValue(day) { try workbook().page(at: 0) }
    }
}

extension OfficePage {
    fileprivate func box(_ name: String) -> TextBox? {
        elements.lazy.compactMap { if case .textBox(let box) = $0, box.name == name { box } else { nil } }.first
    }

    fileprivate var lines: [Connector] {
        elements.compactMap { if case .connector(let line) = $0 { line } else { nil } }
    }

    /// The bar or the parts of the icon in a cell.
    fileprivate func shapes(in cell: OfficeFrame) -> [AutoShape] {
        elements.compactMap { element in
            guard case .shape(let shape) = element, shape.isDecorative, shape.frame.y >= cell.y, shape.frame.maxY <= cell.maxY,
                  shape.frame.x >= cell.x, shape.frame.maxX <= cell.maxX else { return nil }
            return shape
        }
    }

    /// The names of all cells with this color, column by column.
    fileprivate func cells(filled color: String) -> String {
        // Behind a bar, or text that runs into the next cell, the fill is a rectangle of its own.
        let filled = elements.compactMap { element -> OfficeFrame? in
            switch element {
            case .textBox(let box) where box.fill == .hex(color): box.frame
            case .shape(let shape) where shape.fill == .hex(color) && !shape.isDecorative: shape.frame
            default: nil
            }
        }
        return elements.compactMap { element -> String? in
            guard case .textBox(let box) = element, filled.contains(box.frame) else { return nil }
            return box.name
        }.sorted().joined(separator: " ")
    }
}
