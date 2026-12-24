import Foundation
import SwiftOfficeCore
@testable import SwiftXLSX
import Testing

/// The colors are those that LibreOffice shows, except where a comment says otherwise.
@Suite("Color scales")
struct ColorScaleTests {
    private static let values = [1.0, 2, 3, 5, 8, 20, 60, 100]

    private static func thresholds(_ stops: [(String, String?)]) -> String {
        stops.map { "<cfvo type=\"\($0.0)\"\($0.1.map { " val=\"\($0)\"" } ?? "")/>" }.joined()
    }

    /// A workbook with `values` in column A, whose color scale has other thresholds than those that are written for new ones.
    private static func workbook(_ stops: [(String, String?)], values: [Double] = values) throws -> Workbook {
        var sheet = Worksheet(name: "Data")
        for (row, value) in values.enumerated() { sheet[row + 1, 1] = Cell(.number(value)) }
        let colors: [OfficeColor] = stops.count == 3 ? ["FF0000", "FFFF00", "0000FF"] : ["FF0000", "0000FF"]
        sheet.conditionalFormats = [ConditionalFormatRule(
            ranges: [try CellRange("A1:A8")], type: .colorScale, colorScaleColors: colors
        )]
        var package = try OPCPackage(data: Workbook(sheets: [sheet]).data())
        let path = "/xl/worksheets/sheet1.xml"
        let xml = String(decoding: try #require(package.partData(path)), as: UTF8.self)
        let written = thresholds(stops.count == 3 ? [("min", nil), ("percentile", "50"), ("max", nil)] : [("min", nil), ("max", nil)])
        #expect(xml.contains(written))
        package.setBinaryPart(path, data: Data(xml.replacingOccurrences(of: written, with: thresholds(stops)).utf8))
        return try Workbook(data: package.serialize())
    }

    private static func colors(_ workbook: Workbook) throws -> [String] {
        let layout = SheetLayout(
            sheet: workbook.sheets[0], book: workbook, epoch1904: false, appearance: WorkbookAppearance(), printArea: [],
            isFirstArea: true, titleRows: nil, titleColumns: nil, tables: [], package: nil, limits: .standard
        )
        let styles = layout.evaluateConditionalStyleOverrides()
        return try (1...8).map { try #require(styles[CellAddress(row: $0, column: 1)]?.backgroundColor?.hexString) }
    }

    @Test("Colors stand at the thresholds of the file", arguments: [
        ([("min", nil), ("percentile", "50"), ("max", nil)], "FF0000 FF2E00 FF5D00 FFB900 FBFB04 DADA25 6D6D92 0000FF"),
        ([("min", nil), ("percent", "50"), ("max", nil)], "FF0000 FF0500 FF0A00 FF1500 FF2400 FF6200 CECE31 0000FF"),
        ([("num", "2"), ("num", "10"), ("num", "50")], "FF0000 FF0000 FF2000 FF6000 FFBF00 BFBF40 0000FF 0000FF"),
        ([("num", "5"), ("num", "20")], "FF0000 FF0000 FF0000 FF0000 CC0033 0000FF 0000FF 0000FF"),
        ([("formula", "$A$2"), ("formula", "A5*2"), ("formula", "SUM($A$1:$A$6)")],
         "FF0000 FF0000 FF1200 FF3700 FF6D00 D3D32C 0000FF 0000FF"),
        ([("num", "$A$3"), ("percentile", "75"), ("max", nil)], "FF0000 FF0000 FF0000 FF1200 FF2F00 FFA000 92926D 0000FF"),
        ([("num", "8"), ("num", "8"), ("num", "8")], "FF0000 FF0000 FF0000 FF0000 FF0000 0000FF 0000FF 0000FF"),
        ([("num", "-50"), ("num", "0"), ("num", "200")], "FEFE01 FDFD02 FCFC03 F9F906 F5F50A E6E619 B3B34C 80807F"),
        // LibreOffice takes 0 for a formula with an error. Here the color stands where it usually does.
        ([("min", nil), ("formula", "1/0"), ("max", nil)], "FF0000 FF2E00 FF5D00 FFB900 FBFB04 DADA25 6D6D92 0000FF")
    ] as [([(String, String?)], String)])
    func thresholds(stops: [(String, String?)], expected: String) throws {
        let colors = try Self.colors(Self.workbook(stops)), wanted = expected.split(separator: " ")
        func parts(_ hex: some StringProtocol) -> [Int] {
            let number = Int(hex, radix: 16) ?? -1
            return [number >> 16, number >> 8 & 255, number & 255]
        }
        #expect(wanted.count == colors.count)
        for (color, want) in zip(colors, wanted) {
            #expect(zip(parts(color), parts(want)).allSatisfy { abs($0 - $1) <= 1 }, "\(color) is not \(want)")
        }
    }

    @Test func savingKeepsTheThresholds() throws {
        let stops: [(String, String?)] = [("num", "2"), ("formula", "Data!$A$5"), ("percent", "90")]
        var workbook = try Self.workbook(stops)
        workbook.sheets[0].conditionalFormats[0].colorScaleColors[0] = "00FF00"
        workbook.sheets[0].name = "New name"
        let saved = try OPCPackage(data: workbook.data())
        let xml = String(decoding: try #require(saved.partData("/xl/worksheets/sheet1.xml")), as: UTF8.self)
        #expect(xml.contains(Self.thresholds([("num", "2"), ("formula", "'New name'!$A$5"), ("percent", "90")])))
        let decoded = try JSONDecoder().decode(Workbook.self, from: JSONEncoder().encode(workbook))
        #expect(decoded.sheets[0].conditionalFormats == workbook.sheets[0].conditionalFormats)
        // The usual thresholds are no difference to a rule made in code.
        let usual = try Self.workbook([("min", nil), ("percentile", "50"), ("max", nil)]).sheets[0].conditionalFormats[0]
        let range = try CellRange("A1:A8")
        let own = ConditionalFormatRule(ranges: [range], type: .colorScale, colorScaleColors: ["FF0000", "FFFF00", "0000FF"])
        #expect(usual == own)
    }

    @Test("Thresholds no scale can have", arguments: ["1e308", "-1e308", "nan", "inf", "", "x", "A1048577", "1/0"])
    func hostileThresholds(value: String) throws {
        for kind in ["num", "percent", "percentile", "formula"] {
            for values in [Self.values, [1e308, -1e308, 0, 0, 0, 0, 0, 0], [5, 5, 5, 5, 5, 5, 5, 5]] {
                let workbook = try Self.workbook([(kind, value), (kind, value), (kind, value)], values: values)
                #expect(try Self.colors(workbook).count == 8)
            }
        }
    }

    @Test("A threshold can be a name of the workbook or of the sheet", arguments: [true, false])
    func nameAsThreshold(isGlobal: Bool) throws {
        var sheet = Worksheet(name: "Data", rows: [[0, 100], [50], [100]])
        var rule = ConditionalFormatRule(
            ranges: [try CellRange("A1:A2")], type: .colorScale, colorScaleColors: [.hex("FF0000"), .hex("0000FF")]
        )
        rule.colorScaleStops = [ColorScaleStop(kind: .num, value: "0"), ColorScaleStop(kind: .formula, value: "Goal")]
        sheet.conditionalFormats = [rule]
        if !isGlobal { sheet.definedNames = ["Goal": "Data!$B$1"] }
        let book = Workbook(sheets: [sheet], definedNames: isGlobal ? ["Goal": "Data!$B$1"] : [:])
        let layout = SheetLayout(
            sheet: book.sheets[0], book: book, epoch1904: false, appearance: WorkbookAppearance(), printArea: [],
            isFirstArea: true, titleRows: nil, titleColumns: nil, tables: [], package: nil, limits: .standard
        )
        #expect(layout.evaluateConditionalStyleOverrides()[try CellAddress("A2")]?.backgroundColor?.hexString == "800080")
    }
}
