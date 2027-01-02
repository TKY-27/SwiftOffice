import Foundation
import SwiftOffice

extension OfficeSamples {
    static func excel() throws -> [(String, Workbook)] {
        var filtered = Worksheet(name: "Filtered", rows: [["a", "b"], [1, 2]])
        filtered.autoFilterRange = try CellRange("A1:B2")
        filtered.definedNames = ["Print_Area": "Filtered!$A$1:$B$2", "Print_Titles": "Filtered!$1:$1"]
        var macros = Workbook(sheets: [filtered])
        macros.variant = .xltx
        return [
            ("empty", Workbook()), ("everything", try everything()), ("template", macros), ("limits", try limits()),
            ("pivots", try pivots()),
            ("old-dates", Workbook(sheets: [Worksheet(name: "Dates", rows: [[Cell(.date(date))]])], uses1904DateSystem: true)),
            ("csv", try Workbook(csv: "a,1,2026-01-02\r\n\"=1+1\",TRUE,1e400\r\n"))
        ]
    }

    static func everything() throws -> Workbook {
        var rules = try ruleSheet()
        rules.sparklineGroups = try SparklineGroup.Kind.allCases.enumerated().map { index, kind in
            SparklineGroup(
                kind: kind, items: [.init(location: try CellAddress(row: 30 + index, column: 1), formula: "'It''s & <data>'!A1:C1")],
                showsMarkers: true, showsHighPoint: true, showsLowPoint: true, showsFirstPoint: true, showsLastPoint: true,
                showsNegativePoints: true, showsAxis: true, includesHiddenCells: true, isRightToLeft: true, lineWeight: 1.5,
                emptyCellDisplay: SparklineGroup.EmptyCellDisplay.allCases[index]
            )
        }
        var hidden = Worksheet(name: "Hidden")
        hidden.visibility = .hidden
        var veryHidden = Worksheet(name: "Very hidden")
        veryHidden.visibility = .veryHidden
        var book = Workbook(
            sheets: [try dataSheet(), try styleSheet(), rules, try tableSheet(), try drawingSheet(), hidden, veryHidden],
            definedNames: ["Rate": "0.25", "Data": "'It''s & <data>'!$A$1:$C$3", "Größe": "\"x & <y>\"", "_under.score": "Rate*2",
                "Both": "1"],
            properties: properties
        )
        book.sheets[0].definedNames = ["Local": "'It''s & <data>'!$A$1", "both": "2"]
        book.recalculate()
        return book
    }

    static func dataSheet() throws -> Worksheet {
        var sheet = Worksheet(name: "It's & <data>", rows: [
            [1, 2.5, -3], ["text", Cell(.text(awkwardText + "\u{0}\u{8}\u{B}\u{FFFE}")), Cell(.text(""))],
            [true, Cell(.date(date)), Cell(.blank)],
            [Cell(.error(.div0)), Cell(.error(.na)), Cell(.number(1e300)), Cell(.number(-0.0))],
            [Cell("東京", phoneticText: "トウキョウ"), Cell(.text("=not a formula")), Cell(.text(" space "))]
        ])
        let formulas = [
            "SUM(A1:C1)", "\"a\"&\"<&>\"", "IFERROR(1/0,\"x\")", "SEQUENCE(3)", "FILTER(A1:C1,A1:C1>0)", "LET(x,1,x+1)",
            "LAMBDA(x,x+1)(2)", "TEXTJOIN(\",\",TRUE,A1:C1)", "XLOOKUP(1,A1:C1,A1:C1)", "Rate*2", "Local+1", "'Styles'!A1", "A1#", "@A1:A3",
            "SUM(Sales[Amount])", "{1,2;3,4}", "STDEV.S(A1:C1)", "CONCAT(A1:C1)", "1/0", "NOW()", "SORT(A1:A3,1,-1)",
            "BYROW(A1:C1,LAMBDA(r,SUM(r)))",
            "SUBTOTAL(9,A1:A3)", "INDIRECT(\"A1\")", "NOSUCHFUNCTION(1)", "SUM(A:A)", "SUM(1:1)", "-A1^2%", "A1:C1 B1:B3", "(A1,B1)"
        ]
        for (index, formula) in formulas.enumerated() {
            try sheet.set(Cell(formula: formula), at: "F\(1 + index * 4)")
        }
        try sheet.set(Cell("link", hyperlink: "https://example.com/?a=1&b=2#part"), at: "A10")
        try sheet.set(Cell("link", hyperlink: "#'It''s & <data>'!A1"), at: "A11")
        try sheet.set(Cell("link", hyperlink: "mailto:a@example.com?subject=ä b"), at: "A12")
        try sheet.set(Cell(1, formula: nil, hyperlink: "#Rate"), at: "XFD1048576")
        sheet.comments = [
            try CellAddress("A1"): CellComment(author: "A & B", text: awkwardText), try CellAddress("C3"): CellComment(text: ""),
            try CellAddress("XFD1048576"): CellComment(author: "Last", text: "corner")
        ]
        sheet.mergedRanges = [try CellRange("B20:C22"), try CellRange("D20:D20"), try CellRange("E25:E27")]
        sheet.columnWidths = [1: 20, 3: 0, 5: 255, 16_384: 9.5]
        sheet.rowHeights = [1: 30, 7: 0, 1_048_576: 409]
        sheet.hiddenRows = [8, 9]
        sheet.hiddenColumns = [4, 300]
        sheet.freezePane = WorksheetFreezePane(frozenRows: 1, frozenColumns: 2)
        sheet.tabColor = "#FF0000"
        sheet.pageSetup = WorksheetPageSetup(
            orientation: .landscape, paperSize: 9, scale: 80, fitToWidth: 1, fitToHeight: 0, margins: WorksheetPageMargins()
        )
        return sheet
    }

    static func styleSheet() throws -> Worksheet {
        var styles = [CellStyle(
            fontName: "Arial & <x>", fontSize: 10.5, fontColor: "#112233", backgroundColor: "#445566", isBold: true, isItalic: true,
            isUnderlined: true, isStrikethrough: true, wrapsText: true, shrinksToFit: true, alignment: .left, verticalAlignment: .center,
            indent: 3, textRotation: 45, protection: CellProtection(isLocked: false, isHidden: true), numberFormat: "#,##0.00"
        )]
        styles += [CellStyle.Alignment.left, .center, .right, .fill, .centerContinuous, .distributed,
            .justified].map { CellStyle(alignment: $0) }
        styles += [CellStyle.VerticalAlignment.top, .center, .bottom, .distributed, .justified].map { CellStyle(verticalAlignment: $0) }
        styles += [-90, 90, 255].map { CellStyle(textRotation: $0) }
        styles += CellBorderLineStyle.allCases.map { CellStyle(borders: .all($0, color: "#00AA00")) }
        styles.append(CellStyle(borders: CellBorders(diagonal: CellBorderEdge(), hasDiagonalUp: true, hasDiagonalDown: true)))
        let formats = [
            "General", "0%", "yyyy-mm-dd hh:mm", "[Red]-0.0;\"<&>\"0;;@", "[$€-407] #,##0", "@", "# ?/?", "0.00E+00", "[h]:mm:ss", "",
            "[>=100]\"big\";General"
        ]
        styles += formats.map { CellStyle(numberFormat: $0) }
        let colors: [OfficeColor] = [.scheme(.accent1), .scheme(.text2).tinted(40), .scheme(.background1).shaded(20),
            .rgb(1, 2, 3).withOpacity(50)]
        styles += colors.map { CellStyle(fontColor: $0, backgroundColor: $0) }
        return Worksheet(name: "Styles", rows: styles.map { [Cell(1.5, style: $0), Cell(style: $0)] })
    }

    static func ruleSheet() throws -> Worksheet {
        var sheet = Worksheet(name: "Rules", rows: (1...20).map { [Cell(.number(Double($0))), "text"] })
        let range = try CellRange("A1:A20")
        let style = CellStyle(
            fontColor: "#FF0000", backgroundColor: "#FFFF00", isBold: true, isItalic: true, isUnderlined: true, isStrikethrough: true,
            borders: .all(.thin), numberFormat: "0.00"
        )
        let operators: [DataValidation.Operator] = [
            .between, .notBetween, .equal, .notEqual, .lessThan, .lessThanOrEqual, .greaterThan, .greaterThanOrEqual
        ]
        let types: [ConditionalFormatRule.RuleType] = [
            .expression, .containsText, .notContainsText, .beginsWith, .endsWith, .duplicateValues, .uniqueValues, .blanks, .notBlanks,
            .containsErrors, .notContainsErrors, .top10, .aboveAverage
        ]
        var rules = operators.enumerated().map { index, comparison in
            ConditionalFormatRule(ranges: [range], type: .cellIs, priority: index, operator: comparison, formulas: ["1", "5"], style: style)
        }
        rules += types.map { type in
            ConditionalFormatRule(
                ranges: [range, CellRange.columnC], type: type, formulas: type == .expression ? ["A1>\"<\""] : [], text: "te\"x<t", rank: 3,
                isPercent: true, isBottom: true, style: style
            )
        }
        rules.append(ConditionalFormatRule(ranges: [range], type: .top10))
        rules.append(ConditionalFormatRule(ranges: [range], type: .colorScale, colorScaleColors: ["#FF0000", "#00FF00"]))
        rules.append(ConditionalFormatRule(ranges: [range], type: .colorScale, colorScaleColors: ["#FF0000", "#FFFF00", "#00FF00"]))
        sheet.conditionalFormats = rules

        let kinds: [DataValidation.ValidationType] = [.none, .whole, .decimal, .date, .time, .textLength]
        var validations: [DataValidation] = []
        for (index, comparison) in operators.enumerated() {
            validations.append(DataValidation(
                ranges: [try CellRange("D\(index + 1):D\(index + 1)")], type: kinds[index % kinds.count], operator: comparison,
                allowsBlank: false,
                showsInputMessage: false, showsErrorMessage: true, errorStyle: .warning, formula1: "1", formula2: "2",
                promptTitle: "Title & <x>", prompt: "Prompt", errorTitle: "Error", error: awkwardText
            ))
        }
        validations.append(DataValidation(ranges: [try CellRange("E1:E5")], formula1: "\"One,Two & <three>\""))
        validations.append(DataValidation(ranges: [try CellRange("F1:F5")], errorStyle: .information, formula1: "Data"))
        validations.append(DataValidation(ranges: [try CellRange("G1:G5")], type: .custom, formula1: "G1>\"<\""))
        sheet.dataValidations = validations
        return sheet
    }

    static func tableSheet() throws -> Worksheet {
        var sheet = Worksheet(name: "Tables", rows: [
            ["Item", "Amount", "", "Item"], ["a", 1, 2, 3], ["b", 4, 5, 6], ["Total", Cell(formula: "SUBTOTAL(109,Sales[Amount])")]
        ])
        try sheet.set(Cell(2026), at: "F1")
        try sheet.set("Two\nlines", at: "G1")
        try sheet.set("[odd]'#", at: "H1")
        try sheet.set(1, at: "F2")
        sheet.tables = [
            SpreadsheetTable(
                name: "Sales", sheetName: "Tables", range: try CellRange("A1:D4"), columnNames: ["Item", "Amount", "", "Item"],
                hasTotalsRow: true
            ),
            SpreadsheetTable(
                name: "Odd headers", sheetName: "Tables", range: try CellRange("F1:H2"), columnNames: ["2026", "Two\nlines", "[odd]'#"]
            ),
            SpreadsheetTable(
                name: "NoHeader", sheetName: "Tables", range: try CellRange("J1:K3"), columnNames: ["x", "y"], hasHeaderRow: false
            ),
            SpreadsheetTable(name: "HeaderOnly", sheetName: "Tables", range: try CellRange("M1:M1"), columnNames: ["only"])
        ]
        return sheet
    }

    static func drawingSheet() throws -> Worksheet {
        var sheet = Worksheet(name: "Drawings", rows: [["", "North", "South"], ["Q1", 1, 2], ["Q2", 3, 4]])
        for (index, chart) in charts.enumerated() {
            try sheet.addChart(chart, at: "A\(10 + index * 16)", offset: .pt(x: 3, y: 4), name: "Chart \(index)", altText: "Alt & <x>")
        }
        for (index, kind) in ChartKind.allCases.enumerated() {
            try sheet.addChart(kind, from: "A1:C3", title: "Follows", at: "J\(10 + index * 16)", seriesInRows: index.isMultiple(of: 2))
        }
        let crop = ImageCrop(leadingPercent: 10, topPercent: 5, trailingPercent: 0, bottomPercent: 20)
        try sheet.addPicture(png, at: "E1", size: .pt(width: 30, height: 20), name: "Picture & <x>", altText: "Alt", crop: crop)
        try sheet.addPicture(gif, at: "F1", size: .pt(width: 0, height: 0))
        return sheet
    }

    /// Lengths and names at the limits of Excel. The API accepts all of them.
    static func limits() throws -> Workbook {
        var sheet = Worksheet(name: String(repeating: "n", count: 31), rows: [[Cell(.text(String(repeating: "x", count: 32_767)))]])
        try sheet.set(Cell(formula: "\"" + String(repeating: "y", count: 255) + "\"&A1"), at: "B1")
        try sheet.set(Cell(formula: "1" + String(repeating: "+1", count: 4_000)), at: "B2")
        let title = String(repeating: "t", count: 32)
        let long = String(repeating: "long ", count: 51)
        sheet.dataValidations = [DataValidation(
            ranges: [try CellRange("C1:C2")], formula1: "\"One,Two\"", promptTitle: title, prompt: long, errorTitle: title, error: long
        )]
        sheet.comments = [try CellAddress("A1"): CellComment(author: long, text: String(repeating: "z", count: 32_767))]
        sheet.tables = [SpreadsheetTable(name: "R1C1", sheetName: sheet.name, range: try CellRange("E1:E3"), columnNames: [long])]
        return Workbook(sheets: [sheet], definedNames: ["Long.name_\(String(repeating: "n", count: 200))": "1"])
    }

    static func pivots() throws -> Workbook {
        let source = Worksheet(name: "Source", rows: [
            ["Region", "Year", "Amount", "Paid"], ["North & <x>", 2025, 1.5, true], ["South", 2026, 2, false],
            ["North & <x>", 2026, 3, true],
            [Cell(.blank), 2025, Cell(.date(date)), true]
        ])
        var tables: [PivotTable] = []
        for (index, aggregation) in PivotTable.Aggregation.allCases.enumerated() {
            tables.append(PivotTable(
                name: "Pivot \(index)", sourceSheetName: "Source", sourceRange: try CellRange("A1:D5"), targetSheetName: "Pivots",
                targetOrigin: try CellAddress(row: 5 + index * 12, column: 1), rowFields: ["Region"], columnFields: ["Year"],
                valueFields: [
                    .init(sourceColumn: "Amount", displayName: "Value \(index)", aggregation: aggregation, numberFormat: "0.00"),
                    .init(sourceColumn: "Amount", aggregation: .count)
                ],
                filterFields: [.init(sourceColumn: "Paid", selectedValues: index == 0 ? nil : ["TRUE"])],
                showsRowGrandTotals: index.isMultiple(of: 2), showsColumnGrandTotals: index.isMultiple(of: 3)
            ))
        }
        tables.append(PivotTable(
            name: "Rows only", sourceSheetName: "Source", sourceRange: try CellRange("A1:D5"), targetSheetName: "More",
            targetOrigin: try CellAddress("B3"), rowFields: ["Region", "Year"], valueFields: [.init(sourceColumn: "Amount")]
        ))
        tables.append(PivotTable(
            name: "Columns only", sourceSheetName: "Source", sourceRange: try CellRange("A1:D5"), targetSheetName: "More",
            targetOrigin: try CellAddress("B20"), columnFields: ["Paid"], valueFields: [.init(sourceColumn: "Amount")]
        ))
        var book = Workbook(sheets: [source, Worksheet(name: "Pivots"), Worksheet(name: "More")], pivotTables: tables)
        try book.refreshPivotTables()
        return book
    }

    static func streamed() throws -> Data {
        var data = Data()
        let writer = StreamingXLSXWriter(sheetName: "It's & <one>", uses1904DateSystem: true) { data.append($0) }
        try writer.writeRow([.text(awkwardText), .number(1.5), .boolean(true), .date(date), .error(.value), .blank, .text("")])
        try writer.writeRow([
            StreamingCell(column: 2, value: .number(3), formula: "SUM(A1:B1)"),
            StreamingCell(column: 5, value: .blank, formula: "SEQUENCE(2)"),
            StreamingCell(column: 7, value: .text("a"), formula: "\"a\"")
        ], rowIndex: 10)
        try writer.writeRow([])
        try writer.startSheet(named: "Empty")
        try writer.startSheet(named: "Third")
        for row in 1...300 { try writer.writeRow([.number(Double(row)), .text("row \(row % 7)")]) }
        try writer.finish()
        return data
    }
}

private extension CellRange {
    static let columnC = (try? CellRange("C1:C20")) ?? { preconditionFailure("C1:C20 is a range") }()
}
