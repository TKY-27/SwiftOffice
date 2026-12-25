import Foundation
import Testing
@testable import SwiftXLSX

@Suite("Inverse distributions, BESSELI, lossless <v>, preserved tabs, compact cells, stack-safe recalc")
struct NumericalAccuracyTests {
    private func evaluate(_ formulas: [String], setup: ((inout Worksheet) -> Void)? = nil) -> [CellValue?] {
        var sheet = Worksheet(name: "Calc")
        setup?(&sheet)
        for (idx, formula) in formulas.enumerated() { sheet["Z\(idx + 1)"] = Cell(formula: formula) }
        var workbook = Workbook(sheets: [sheet])
        workbook.recalculate()
        return formulas.indices.map { workbook.sheets[0]["Z\($0 + 1)"]?.value }
    }

    private func expectNumber(_ value: CellValue?, _ expected: Double, relTol: Double, _ label: String) {
        guard case .number(let actual) = value else {
            Issue.record("\(label): expected number, got \(String(describing: value))")
            return
        }
        let scale: Double = max(1.0, abs(expected))
        #expect(abs(actual - expected) <= relTol * scale, "\(label): \(actual) vs \(expected)")
    }

    // MARK: - Inverse distributions (scipy.stats oracle values)

    @Test func inverseBetaAndStudentTFlatTailsMatchSciPy() {
        let cases: [(String, Double, Double)] = [
            ("T.INV(0.025, 500)", -1.9647198375, 1e-9),
            ("T.INV(0.025, 1000)", -1.9623390808, 1e-9),
            ("T.INV(0.975, 1000)", 1.9623390808, 1e-9),
            ("T.INV.2T(0.05, 1000)", 1.9623390808, 1e-9),
            ("T.INV(1-1E-12, 1000)", 7.1242321274, 1e-7),
            ("F.INV(0.999999, 100, 1000)", 1.8982090228, 1e-8),
            ("BETA.INV(0.05, 500, 0.5)", 0.9961639969, 1e-9),
            ("BETA.INV(0.0001, 500, 0.5)", 0.9849698318, 1e-9),
            ("T.INV(0.3, 2)", -0.6172133998483678, 1e-9),
            ("CHISQ.INV(0.5, 1000)", 999.333412403381, 1e-9),
            ("GAMMA.INV(0.001, 0.1, 1)", 6.073048362407869e-31, 1e-40),
            ("GAMMA.INV(0.999999, 1000, 1)", 1157.577911008724, 1e-9)
        ]
        let values = evaluate(cases.map(\.0))
        for (idx, entry) in cases.enumerated() {
            expectNumber(values[idx], entry.1, relTol: entry.2, entry.0)
        }
    }

    // Independent quadrature and log-factorial references calculated with mpmath at 30–40 digits.
    @Test func largeCountsAndUnequalBetaShapes() throws {
        let cases: [(String, Double)] = [
            ("BETA.DIST(4.81973454759E-8,0.244577954435,7826955.60128,TRUE)", 0.8099589871995787),
            ("T.DIST.2T(0.864678225003,1036784778)", 0.38721542440717827),
            ("T.INV.2T(0.0066382547179,5320639702)", 2.714466833978933),
            ("F.DIST.RT(0.844840135915,2,1421498373)", 0.4296260347097753),
            ("BINOM.DIST(91814122,306118630,0.3,TRUE)", 0.003709678720106645),
            ("BINOM.DIST(1955039,6526273,0.3,TRUE)", 0.007586006449652245),
            ("BINOM.DIST(91814122,306118630,0.3,FALSE)", 1.3809437719820213e-6),
            ("BINOM.DIST.RANGE(306118630,0.3,91900000,91900800)", 2.661657807725124e-16),
            ("BINOM.INV(306118630,0.3,0.003709)", 91814122),
            ("NEGBINOM.DIST(214304508,91814122,0.3,TRUE)", 0.9962917022236653),
            ("NEGBINOM.DIST(214304508,91814122,0.3,FALSE)", 4.141862909679737e-7),
            ("POISSON.DIST(1E9,1E9,FALSE)", 1.2615662609049495e-5)
        ]
        let values = evaluate(cases.map(\.0))
        for (index, entry) in cases.enumerated() {
            let value = try #require(values[index]?.doubleValue, "\(entry.0)")
            #expect(abs(value / entry.1 - 1) < 1e-10, "\(entry.0) gave \(value)")
        }
    }

    @Test func tinyPivotsAndUpperTailsKeepTheirScale() throws {
        // One degree of freedom is the square of a standard normal. This checks the tail independently.
        let values = evaluate(["MDETERM({1E-16})*1E16", "MDETERM({1E-15,2E-15;3E-15,4E-15})*1E30",
                               "CHISQ.INV.RT(1E-300,1)", "MINVERSE({1,2;2,4})"])
        expectNumber(values[0], 1, relTol: 1e-14, "single pivot")
        expectNumber(values[1], -2, relTol: 1e-14, "scaled determinant")
        let quantile = try #require(values[2]?.doubleValue)
        #expect(abs(Foundation.erfc(sqrt(quantile / 2)) / 1e-300 - 1) < 1e-11)
        #expect(values[3] == .error(.num))
    }

    @Test func betaQuantileNearOneRoundsToNearestDouble() {
        // The 50-digit root starts at 0.99999816691532710857757. Even one ulp changes the tail by 7.6e-10.
        let values = evaluate(["BETA.INV(1.08211807073E-7,6359944.74255,0.11224874033)"])
        #expect(values[0] == .number(0.9999981669153271))
    }

    // MARK: - BESSELI (scipy.special.iv oracle values)

    @Test func besselIUsesSeriesUntilHankelExpansionConverges() {
        // scipy.special.iv(n, x); Hankel's expansion previously diverged here (wrong sign / 1e5x error).
        let cases: [(String, Double)] = [
            ("BESSELI(41, 20)", 315_506_076_992_025.25),
            ("BESSELI(50, 20)", 5.442008402752998e18),
            ("BESSELI(41, 25)", 22_357_345_655_849.004),
            ("BESSELI(50, 25)", 6.038839050370019e17),
            ("BESSELI(100, 3)", 1.0262740175651899e42),
            ("BESSELI(700, 1)", 1.528500390233903e302)
        ]
        let values = evaluate(cases.map(\.0))
        for (idx, entry) in cases.enumerated() {
            expectNumber(values[idx], entry.1, relTol: 1e-12, entry.0)
        }
    }

    @Test func binomialQuantilesIncludeTheJumpAtAlpha() {
        // With four fair trials the first two masses are 1/16 and 4/16. The upper tail is symmetric.
        let values = evaluate(["BINOM.INV(4,0.5,0.3125)", "BINOM.INV(4,0.5,0.6875)", "BINOM.INV(4,0.5,0.68750001)"])
        #expect(values == [.number(1), .number(2), .number(3)])
    }

    // MARK: - BINOM.INV strict alpha bounds

    @Test func binomInvRejectsAlphaZeroAndOne() {
        let values = evaluate([
            "BINOM.INV(10, 0.5, 0)", "BINOM.INV(10, 0.5, 1)", "CRITBINOM(10, 0.5, 0)", "CRITBINOM(10, 0.5, 1)",
            "BINOM.INV(10, 0.5, 0.5)"
        ])
        for value in values.prefix(4) { #expect(value == .error(.num)) }
        #expect(values[4] == .number(5))
    }

    // MARK: - DBNum positional Kanji

    @Test func dbNumGroupedFormatsUsePositionalKanji() {
        let values = evaluate([
            "TEXT(123, \"[DBNum1]General\")", "TEXT(123, \"[DBNum1]#,##0\")",
            "TEXT(123, \"[DBNum2]General\")", "TEXT(123, \"[DBNum2]#,##0\")",
            "TEXT(1234567, \"[DBNum1]#,##0\")", "TEXT(1234.5, \"[DBNum1]#,##0.00\")",
            "TEXT(1234, \"[DBNum1]0\")", "TEXT(0, \"[DBNum1]#,##0\")"
        ])
        #expect(values == [
            .text("百二十三"), .text("百二十三"), .text("壱百弐拾参"), .text("壱百弐拾参"),
            .text("百二十三万四千五百六十七"), .text("千二百三十四.五〇"), .text("一二三四"), .text("〇")
        ])
        #expect(Cell(.number(1234), style: CellStyle(numberFormat: "[DBNum1]#,##0")).displayText(uses1904DateSystem: false) == "千二百三十四")
        #expect(Cell(.number(1234), style: CellStyle(numberFormat: "[DBNum1]0")).displayText(uses1904DateSystem: false) == "一二三四")
        #expect(Cell(.number(1234), style: CellStyle(numberFormat: "[DBNum3]#,##0")).displayText(uses1904DateSystem: false) == "１,２３４")
    }

    // MARK: - Pivot error propagation

    @Test func pivotAggregationsPropagateSourceErrors() throws {
        let records: [[PivotBucketKey]] = [[.number(2)], [.error(.na)], [.number(4)], [.error(.div0)]]
        for aggregation in PivotTable.Aggregation.allCases {
            let result = PivotTableEngine.evaluateAggregation(aggregation, records: records, fieldIndex: 0)
            switch aggregation {
            case .count: #expect(result == .number(4))
            case .countNums: #expect(result == .number(2))
            default: #expect(result == .error(.na), "\(aggregation)")
            }
        }
        let clean = PivotTableEngine.evaluateAggregation(.sum, records: [[.number(2)], [.number(4)]], fieldIndex: 0)
        #expect(clean == .number(6))

        let sheet = Worksheet(name: "Data", rows: [
            ["Region", "Revenue"], ["East", 10], ["East", Cell(.error(.na))], ["West", 5]
        ])
        let pivot = PivotTable(
            name: "Errors", sourceSheetName: "Data", sourceRange: try CellRange("A1:B4"),
            targetSheetName: "Data", targetOrigin: try CellAddress("D1"),
            rowFields: ["Region"], valueFields: [.init(sourceColumn: "Revenue", aggregation: .sum)]
        )
        var workbook = Workbook(sheets: [sheet], pivotTables: [pivot])
        try PivotTableEngine.refresh(pivot, in: &workbook)
        let outputs = workbook.sheets[0].cells.filter { $0.key.column >= 4 }.map(\.value.value)
        #expect(outputs.contains(.error(.na)))
        #expect(outputs.contains(.number(5)))
    }

    // MARK: - Lossless <v>

    @Test func numericValuesSerializeAsShortestRoundTripText() throws {
        let tricky: Double = 0.1 + 0.2
        let sheet = Worksheet(name: "Num", rows: [
            [Cell(.number(tricky)), Cell(.number(1e-5)), Cell(.number(-0.0)), Cell(.number(1e20)),
             Cell(.number(123)), Cell(.number(-2.5e-300)), Cell(.number(9_007_199_254_740_992)),
             Cell(.number(18_014_398_509_481_984))]
        ])
        let data = try Workbook(sheets: [sheet]).data()
        let xml = String(decoding: try #require(try ZIPArchive(data: data)["xl/worksheets/sheet1.xml"]), as: UTF8.self)
        for literal in ["<v>0.30000000000000004</v>", "<v>1E-05</v>", "<v>0</v>", "<v>1E+20</v>",
                        "<v>123</v>", "<v>-2.5E-300</v>", "<v>9007199254740992</v>",
                        "<v>1.8014398509481984E+16</v>"] {
            #expect(xml.contains(literal), "missing \(literal)")
        }
        let reopened = try Workbook(data: data)
        #expect(reopened.sheets[0]["A1"]?.value == .number(tricky))
        #expect(reopened.sheets[0]["A1"]?.displayText(uses1904DateSystem: false) == "0.3")
        #expect(reopened.sheets[0]["F1"]?.value == .number(-2.5e-300))

        var chunks: [Data] = []
        let writer = StreamingXLSXWriter(sheetName: "Streamed") { chunk in chunks.append(chunk) }
        try writer.writeRow([.number(tricky), .number(1e-5)])
        try writer.finish()
        let streamed = chunks.reduce(into: Data()) { (acc: inout Data, chunk: Data) in acc.append(chunk) }
        let pkg = try OPCPackage(data: streamed)
        let streamedXML = String(
            decoding: try #require(try pkg.partData("/xl/worksheets/sheet1.xml", limits: .standard)), as: UTF8.self
        )
        #expect(streamedXML.contains("<v>0.30000000000000004</v>"))
        #expect(streamedXML.contains("<v>1E-05</v>"))
    }

    // MARK: - Preserved chartsheet / dialogsheet / macrosheet tabs

    private static func insertingTabs(into data: Data, macro: Bool = false) throws -> Data {
        var archive = try ZIPArchive(data: data)
        let rel = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
        let xlsxMain = "application/vnd.openxmlformats-officedocument.spreadsheetml"
        func edit(_ path: String, _ transform: (String) -> String) throws {
            let idx = try #require(archive.entries.firstIndex { $0.path == path })
            let text = transform(String(decoding: archive.entries[idx].data, as: UTF8.self))
            archive.entries[idx] = ZIPEntry(path: path, data: Data(text.utf8))
        }
        let secondTab = macro
            ? "<sheet name=\"Macro1\" sheetId=\"40\" r:id=\"rIdMac\"/>"
            : "<sheet name=\"Chart1\" sheetId=\"40\" state=\"hidden\" r:id=\"rIdChart\"/>"
        try edit("xl/workbook.xml") { text in
            let marker = "<sheet sheetId=\"2\""
            return text.replacingOccurrences(of: marker, with: secondTab + marker)
                .replacingOccurrences(
                    of: "</sheets>",
                    with: "<sheet name=\"Dialog1\" sheetId=\"41\" r:id=\"rIdDlg\"/></sheets>"
                        + "<definedNames><definedName name=\"_xlnm.Print_Area\" localSheetId=\"3\">Dialog1!$A$1"
                        + "</definedName><definedName name=\"Local\" localSheetId=\"2\">Second!$A$1</definedName>"
                        + "</definedNames>"
                )
        }
        try edit("xl/_rels/workbook.xml.rels") { text in
            let extra = macro
                ? "<Relationship Id=\"rIdMac\" Type=\"http://schemas.microsoft.com/office/2006/relationships/"
                    + "xlMacrosheet\" Target=\"custom/mac1.xml\"/>"
                : "<Relationship Id=\"rIdChart\" Type=\"\(rel)/chartsheet\" Target=\"chartsheets/sheet1.xml\"/>"
            return text.replacingOccurrences(
                of: "</Relationships>",
                with: extra + "<Relationship Id=\"rIdDlg\" Type=\"\(rel)/dialogsheet\" "
                    + "Target=\"dialogsheets/sheet1.xml\"/></Relationships>"
            )
        }
        try edit("[Content_Types].xml") { text in
            text.replacingOccurrences(
                of: "</Types>",
                with: (macro ? "" : "<Override PartName=\"/xl/chartsheets/sheet1.xml\" ContentType=\"\(xlsxMain).chartsheet+xml\"/>")
                    + "<Override PartName=\"/xl/dialogsheets/sheet1.xml\" ContentType=\"\(xlsxMain).dialogsheet+xml\"/>"
                    + "</Types>"
            )
        }
        let main = "http://schemas.openxmlformats.org/spreadsheetml/2006/main"
        archive.entries.append(ZIPEntry(
            // A macrosheet at a neutral path, so only the tab relationship type reveals it.
            path: macro ? "xl/custom/mac1.xml" : "xl/chartsheets/sheet1.xml",
            data: Data("<chartsheet xmlns=\"\(main)\"><sheetViews><sheetView workbookViewId=\"0\"/></sheetViews></chartsheet>".utf8)
        ))
        archive.entries.append(ZIPEntry(
            path: "xl/dialogsheets/sheet1.xml",
            data: Data("<dialogsheet xmlns=\"\(main)\"><sheetViews><sheetView workbookViewId=\"0\"/></sheetViews></dialogsheet>".utf8)
        ))
        return try archive.serialize()
    }

    @Test func chartAndDialogSheetTabsArePreservedInOriginalOrder() throws {
        let base = try Workbook(sheets: [
            Worksheet(name: "First", rows: [["a"]]), Worksheet(name: "Second", rows: [["b"]])
        ]).data()
        var workbook = try Workbook(data: try Self.insertingTabs(into: base))
        #expect(workbook.sheets.map(\.name) == ["First", "Second"])
        #expect(workbook.sheets[1].definedNames["Local"] == "Second!$A$1")

        workbook.sheets[0]["B1"] = Cell(.number(7))
        workbook.sheets.append(Worksheet(name: "Third", rows: [["c"]]))
        let saved = try workbook.data()
        let archive = try ZIPArchive(data: saved)
        let wbXML = String(decoding: try #require(archive["xl/workbook.xml"]), as: UTF8.self)
        let names = wbXML.components(separatedBy: "<sheet ").dropFirst().compactMap { chunk -> String? in
            guard let start = chunk.range(of: "name=\"") else { return nil }
            return String(chunk[start.upperBound...].prefix { $0 != "\"" })
        }
        #expect(names == ["First", "Chart1", "Second", "Dialog1", "Third"])
        #expect(wbXML.contains("<sheet name=\"Chart1\" sheetId=\"40\" state=\"hidden\" r:id=\"rIdChart\"/>"))
        #expect(wbXML.contains("localSheetId=\"3\">Dialog1!$A$1"))
        #expect(wbXML.contains("localSheetId=\"2\">Second!$A$1"))
        #expect(archive["xl/chartsheets/sheet1.xml"] != nil)
        #expect(archive["xl/dialogsheets/sheet1.xml"] != nil)
        let rels = String(decoding: try #require(archive["xl/_rels/workbook.xml.rels"]), as: UTF8.self)
        #expect(rels.contains("rIdChart") && rels.contains("chartsheets/sheet1.xml"))

        let reopened = try Workbook(data: saved)
        #expect(reopened.sheets.map(\.name) == ["First", "Second", "Third"])
        #expect(reopened.sheets[0]["B1"]?.value == .number(7))
    }

    @Test func macroSheetTabsStillTripTheMacroGuard() throws {
        let base = try Workbook(sheets: [
            Worksheet(name: "First", rows: [["a"]]), Worksheet(name: "Second", rows: [["b"]])
        ]).data()
        let withMacro = try Self.insertingTabs(into: base, macro: true)
        #expect(throws: OfficeError.self) { _ = try Workbook(data: withMacro) }
        let allowed = try Workbook(data: withMacro, allowMacros: true)
        #expect(allowed.sheets.map(\.name) == ["First", "Second"])
        let saved = String(
            decoding: try #require(try ZIPArchive(data: try allowed.data())["xl/workbook.xml"]), as: UTF8.self
        )
        #expect(saved.contains("<sheet name=\"Macro1\" sheetId=\"40\" r:id=\"rIdMac\"/>"))
    }

    // MARK: - Compact Cell / CellStyle

    @Test func cellAndStyleLayoutStaysCompactWithCopyOnWriteSemantics() throws {
        #expect(MemoryLayout<Cell>.stride <= 80, "Cell stride \(MemoryLayout<Cell>.stride)")
        #expect(MemoryLayout<CellStyle>.stride == MemoryLayout<Int>.stride)
        #expect(CellStyle().sharesStorage(with: CellStyle()))
        // The formula evaluator has them in every frame of a stack that may have 512 KB.
        #expect(MemoryLayout<Worksheet>.stride <= 512, "Worksheet stride \(MemoryLayout<Worksheet>.stride)")
        #expect(MemoryLayout<Workbook>.stride <= 1024, "Workbook stride \(MemoryLayout<Workbook>.stride)")

        let bold = CellStyle(isBold: true)
        var copy = bold
        #expect(copy.sharesStorage(with: bold))
        copy.isItalic = true
        #expect(!bold.isItalic && copy.isItalic && copy.isBold)
        #expect(!copy.sharesStorage(with: bold))
        #expect(CellStyle(isBold: true) == bold)

        let decoded = try JSONDecoder().decode(CellStyle.self, from: JSONEncoder().encode(copy))
        #expect(decoded == copy)

        var cell = Cell(.text("x"))
        var linked = cell
        linked.hyperlink = "https://example.com"
        linked.phoneticText = "エックス"
        #expect(cell.hyperlink == nil && linked.hyperlink == "https://example.com")
        cell.phoneticText = "a"
        #expect(linked.phoneticText == "エックス")
        linked.hyperlink = nil
        linked.phoneticText = nil
        #expect(linked == Cell(.text("x")))

        var sheet = Worksheet(name: "Styled")
        for row in 1...3 { sheet["A\(row)"] = Cell(.number(Double(row)), style: CellStyle(isBold: true)) }
        let reopened = try Workbook(data: Workbook(sheets: [sheet]).data()).sheets[0]
        let first = try #require(reopened["A1"]?.style), third = try #require(reopened["A3"]?.style)
        #expect(first.isBold && first.sharesStorage(with: third))
    }

    // MARK: - Stack-safe dependency evaluation

    #if !os(WASI) // There are no threads.
    @Test func deepDownwardChainEvaluatesOnSmallThreadStack() {
        final class ResultBox: @unchecked Sendable {
            var top: CellValue?
            var bottom: CellValue?
        }
        let box = ResultBox()
        let done = DispatchSemaphore(value: 0)
        let depth = 15_000
        let thread = Thread {
            var sheet = Worksheet(name: "Chain")
            for row in 1..<depth { sheet[row, 1] = Cell(formula: "A\(row + 1)+1") }
            sheet[depth, 1] = Cell(formula: "1")
            var workbook = Workbook(sheets: [sheet])
            workbook.recalculate()
            box.top = workbook.sheets[0][1, 1]?.value
            box.bottom = workbook.sheets[0][depth, 1]?.value
            done.signal()
        }
        thread.stackSize = 512 * 1024
        thread.start()
        done.wait()
        #expect(box.top == .number(Double(depth)))
        #expect(box.bottom == .number(1))
    }
    #endif

    @Test func cyclesAndConditionalBackEdgesKeepDynamicSemantics() {
        var sheet = Worksheet(name: "Cyc")
        sheet["A1"] = Cell(formula: "IF(FALSE, B1, 1)")
        sheet["B1"] = Cell(formula: "A1+1")
        sheet["A2"] = Cell(formula: "B2+1")
        sheet["B2"] = Cell(formula: "A2+1")
        for row in 3...400 { sheet[row, 3] = Cell(formula: "C\(row + 1)+1") }
        sheet[401, 3] = Cell(formula: "C3")
        sheet["D1"] = Cell(formula: "SUM(C3:C10)")
        var workbook = Workbook(sheets: [sheet])
        workbook.recalculate()
        let out = workbook.sheets[0]
        #expect(out["A1"]?.value == .number(1))
        #expect(out["B1"]?.value == .number(2))
        #expect(out["A2"]?.value == .error(.calc))
        #expect(out["B2"]?.value == .error(.calc))
        #expect(out[3, 3]?.value == .error(.calc))
        #expect(out[401, 3]?.value == .error(.calc))
        #expect(out["D1"]?.value == .error(.calc))
    }

    @Test func rangeLookupsOnlyEvaluateTheirRowBand() {
        let values = evaluate(["SUM(A1:A3)", "SUM(B2:C3)", "COUNT(A:A)"]) { sheet in
            for row in 1...5 {
                sheet["A\(row)"] = Cell(formula: "\(row)*2")
                sheet["B\(row)"] = Cell(.number(Double(row)))
                sheet["C\(row)"] = Cell(formula: "B\(row)*10")
            }
        }
        #expect(values == [.number(12), .number(55), .number(5)])
    }

    // MARK: - appendRow cache

    @Test func appendRowTracksExternalMutations() {
        var sheet = Worksheet(name: "Log")
        #expect(sheet.appendRow(["a"]) == 1)
        #expect(sheet.appendRow(["b"]) == 2)
        sheet["A10"] = Cell(.text("jump"))
        #expect(sheet.appendRow(["c"]) == 11)
        #expect(sheet.appendRow([]) == 12)
        #expect(sheet.appendRow(["d"]) == 12)
        sheet.cells.removeAll()
        #expect(sheet.appendRow(["e"]) == 1)
    }

    // MARK: - Shared formula preservation

    private static func sharedFormulaWorkbook() throws -> Data {
        let base = try Workbook(sheets: [Worksheet(name: "S", rows: [[1], [2], [3]])]).data()
        var archive = try ZIPArchive(data: base)
        let idx = try #require(archive.entries.firstIndex { $0.path == "xl/worksheets/sheet1.xml" })
        var xml = String(decoding: archive.entries[idx].data, as: UTF8.self)
        let cells = [
            "<c r=\"B1\"><f t=\"shared\" ref=\"B1:B3\" si=\"0\">A1*2</f><v>2</v></c>",
            "<c r=\"B2\"><f t=\"shared\" si=\"0\"/><v>4</v></c>",
            "<c r=\"B3\"><f t=\"shared\" si=\"0\"/><v>6</v></c>"
        ]
        for (row, cell) in cells.enumerated() {
            guard let range = xml.range(of: "<c r=\"A\(row + 1)\"") else { continue }
            guard let close = xml.range(of: "</c>", range: range.upperBound..<xml.endIndex) else { continue }
            xml.insert(contentsOf: cell, at: close.upperBound)
        }
        archive.entries[idx] = ZIPEntry(path: "xl/worksheets/sheet1.xml", data: Data(xml.utf8))
        return try archive.serialize()
    }

    @Test func unchangedSharedFormulaGroupsAreKeptVerbatim() throws {
        var workbook = try Workbook(data: try Self.sharedFormulaWorkbook())
        #expect(workbook.sheets[0]["B3"]?.formula == "A3*2")
        workbook.sheets[0]["D1"] = Cell(.text("unrelated"))
        let kept = String(
            decoding: try #require(try ZIPArchive(data: try workbook.data())["xl/worksheets/sheet1.xml"]), as: UTF8.self
        )
        #expect(kept.contains("t=\"shared\" ref=\"B1:B3\" si=\"0\""))
        #expect(kept.components(separatedBy: "t=\"shared\"").count == 4)

        workbook.sheets[0]["B1"] = Cell(formula: "A1*3")
        workbook.recalculate()
        let expanded = String(
            decoding: try #require(try ZIPArchive(data: try workbook.data())["xl/worksheets/sheet1.xml"]), as: UTF8.self
        )
        #expect(!expanded.contains("t=\"shared\""))
        let reopened = try Workbook(data: try workbook.data())
        #expect(reopened.sheets[0]["B2"]?.formula == "A2*2")
        #expect(reopened.sheets[0]["B1"]?.value == .number(3))
    }

    @Test func extremeBesselIBetaInvCoupledRangesAndPreservedMacroSheetSST() throws {
        let mathVals = evaluate([
            "BESSELI(5000, 7500)",
            "BETA.INV(1E-100, 1, 1)",
            "T.INV(1E-250, 6)",
            "ROWS(A1:A100000)"
        ])
        if case .number(let besselVal) = mathVals[0] {
            #expect(abs(besselVal - 5.104671672853600e20) / 5.104671672853600e20 < 1e-9)
        } else {
            Issue.record("Expected finite BESSELI(5000, 7500), got \(String(describing: mathVals[0]))")
        }
        if case .number(let betaVal) = mathVals[1] {
            #expect(betaVal == 1e-100)
        } else {
            Issue.record("Expected exact 1e-100 for BETA.INV(1e-100, 1, 1)")
        }
        if case .number(let tVal) = mathVals[2] {
            #expect(abs(tVal - (-8.344089674985024e41)) / 8.344089674985024e41 < 1e-10)
        } else {
            Issue.record("Expected finite T.INV(1e-250, 6), got \(String(describing: mathVals[2]))")
        }
        #expect(mathVals[3] == .number(100_000))

        // Non-nil Cell.Extras COW isolation when mutating a second extras property.
        var baseCell = Cell(.text("origin"), hyperlink: "https://a.example")
        baseCell.phoneticText = "オリジン"
        var clonedCell = baseCell
        clonedCell.hyperlink = "https://b.example"
        #expect(baseCell.hyperlink == "https://a.example")
        #expect(baseCell.phoneticText == "オリジン")
        #expect(clonedCell.hyperlink == "https://b.example")
        #expect(clonedCell.phoneticText == "オリジン")
    }

    #if !os(WASI) // There are no threads.
    @Test("Coupled downward and upward ranges stay safe on a thread stack of 512 KB")
    func coupledRangesOnSmallThreadStack() {
        final class CoupledResult: @unchecked Sendable { var topA: CellValue? }
        let coupled = CoupledResult()
        let sem = DispatchSemaphore(value: 0)
        let rows = 3_000
        let worker = Thread {
            var sheet = Worksheet(name: "Coupled")
            sheet[1, 2] = Cell(.number(1))
            sheet[1, 3] = Cell(.number(2))
            for r in 2...rows {
                sheet[r, 2] = Cell(formula: "SUM(B\(r - 1):C\(r - 1))")
                sheet[r, 3] = Cell(.number(1))
            }
            for r in 1..<rows {
                sheet[r, 1] = Cell(formula: "SUM(A\(r + 1), B\(r):C\(r))")
            }
            sheet[rows, 1] = Cell(formula: "SUM(B\(rows):C\(rows))")
            var wb = Workbook(sheets: [sheet])
            wb.recalculate()
            coupled.topA = wb.sheets[0][1, 1]?.value
            sem.signal()
        }
        worker.stackSize = 512 * 1024
        worker.start()
        sem.wait()
        if case .number(let topVal)? = coupled.topA {
            #expect(topVal > 1_000_000)
        } else {
            Issue.record("Expected finite number at A1, got \(String(describing: coupled.topA))")
        }
    }
    #endif

    @Test func preservedMacroSheetRetainsSharedStringIndicesAndShiftsSheetNumbers() throws {
        // Preserved macrosheet tab keeps original sharedStrings.xml index 0, blocks duplicate tab names, and shifts SHEET()/SHEETS().
        let baseWB = Workbook(sheets: [
            Worksheet(name: "First", rows: [[Cell(.text("MacroShared0"))]]),
            Worksheet(name: "Second", rows: [[Cell(.number(10))]])
        ])
        var pkg = try OPCPackage(data: try baseWB.data())
        let macroXML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <xm:macrosheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"
                       xmlns:xm="http://schemas.microsoft.com/office/excel/2006/main">
          <sheetData><row r="1"><c r="A1" t="s"><v>0</v></c></row></sheetData>
        </xm:macrosheet>
        """
        pkg.setBinaryPart(
            "/xl/macrosheets/sheet1.xml",
            contentType: "application/vnd.ms-excel.macrosheet+xml",
            data: Data(macroXML.utf8)
        )
        let macroRelID = pkg.addRelationship(
            from: "/xl/workbook.xml",
            type: "http://schemas.microsoft.com/office/2006/relationships/xlMacrosheet",
            target: "macrosheets/sheet1.xml"
        )
        if var wbDoc = try pkg.xmlPart("/xl/workbook.xml") {
            if let sheetsIdx = wbDoc.root.children.firstIndex(where: {
                if case .element(let el) = $0 { return el.localName == "sheets" }
                return false
            }), case .element(var sheetsEl) = wbDoc.root.children[sheetsIdx] {
                let macroTab = SwiftOfficeCore.XMLElement(
                    "sheet",
                    [("name", "Macro1"), ("sheetId", "99"), ("r:id", macroRelID)]
                )
                sheetsEl.children.insert(.element(macroTab), at: 1)
                wbDoc.root.children[sheetsIdx] = SwiftOfficeCore.XMLChild.element(sheetsEl)
            }
            try pkg.setXMLPart("/xl/workbook.xml", contentType: nil, document: wbDoc)
        }
        var loadedMacroWB = try Workbook(data: try pkg.serialize(), allowMacros: true)
        // Replace all strings on worksheets so index 0 ("MacroShared0") is only needed by the preserved macrosheet.
        loadedMacroWB.sheets[0]["A1"] = Cell(.text("BrandNewString"))
        loadedMacroWB.sheets[1]["B1"] = Cell(formula: "SHEET()")
        loadedMacroWB.sheets[1]["B2"] = Cell(formula: "SHEETS()")
        loadedMacroWB.sheets[1]["B3"] = Cell(formula: "SHEET(\"Macro1\")")
        loadedMacroWB.recalculate()
        #expect(loadedMacroWB.sheets[1]["B1"]?.value == CellValue.number(3))
        #expect(loadedMacroWB.sheets[1]["B2"]?.value == CellValue.number(3))
        #expect(loadedMacroWB.sheets[1]["B3"]?.value == CellValue.number(2))

        let resavedArchive = try ZIPArchive(data: try loadedMacroWB.data())
        let sstXML = String(decoding: try #require(resavedArchive["xl/sharedStrings.xml"]), as: UTF8.self)
        #expect(sstXML.contains("<si><t>MacroShared0</t></si><si><t>BrandNewString</t></si>"))

        var dupNameWB = loadedMacroWB
        dupNameWB.sheets[1].name = "macro1"
        #expect(throws: (any Error).self) { _ = try dupNameWB.data() }
    }
}

extension NumericalAccuracyTests {
    @Test("A visible chart is a valid sole workbook tab")
    func chartOnly() throws {
        let book = Workbook(sheets: [Worksheet(name: "First"), Worksheet(name: "Second")])
        var archive = try ZIPArchive(data: Self.insertingTabs(into: book.data()))
        let index = try #require(archive.entries.firstIndex { $0.path == "xl/workbook.xml" })
        let source = String(decoding: archive.entries[index].data, as: UTF8.self)
        let start = try #require(source.range(of: "<sheets>")?.upperBound)
        let end = try #require(source.range(of: "</sheets>")?.lowerBound)
        let chart = #"<sheet name="Chart1" sheetId="40" r:id="rIdChart"/>"#
        let xml = source.replacingCharacters(in: start..<end, with: chart)
        archive.entries[index] = ZIPEntry(path: "xl/workbook.xml", data: Data(xml.utf8))
        let imported = try Workbook(data: archive.serialize())
        #expect(imported.sheets.isEmpty)
        #expect(imported.validate().errors.isEmpty)
        let saved = try ZIPArchive(data: imported.data())
        #expect(saved["xl/chartsheets/sheet1.xml"] == archive["xl/chartsheets/sheet1.xml"])
        #expect(try Workbook(data: saved.serialize()).sheets.isEmpty)
    }
}
