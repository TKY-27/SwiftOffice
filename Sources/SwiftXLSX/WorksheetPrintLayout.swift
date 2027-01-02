import Foundation
import SwiftOfficeCore

/// Keeps a value outside of its owner. The formula evaluator has sheets and workbooks in every frame of its stack, which
/// is small on many threads, so what only the page layout needs must not make them larger.
@propertyWrapper
struct OnHeap<Value: Sendable>: Sendable {
    private final class Storage: Sendable {
        let value: Value
        init(_ value: Value) { self.value = value }
    }

    private var storage: Storage

    init(wrappedValue: Value) { storage = Storage(wrappedValue) }

    var wrappedValue: Value {
        get { storage.value }
        set { storage = Storage(newValue) }
    }
}

extension OnHeap: Equatable where Value: Equatable {
    static func == (lhs: OnHeap, rhs: OnHeap) -> Bool { lhs.storage === rhs.storage || lhs.wrappedValue == rhs.wrappedValue }
}

extension OnHeap: Hashable where Value: Hashable {
    func hash(into hasher: inout Hasher) { hasher.combine(wrappedValue) }
}

/// Default cell sizes and print settings that only the page layout needs. The writer keeps their elements as they are.
struct WorksheetPrintLayout: Sendable, Hashable {
    struct CustomPaper: Sendable, Hashable {
        let size: OfficeSize
        let code: Int?

        init?(_ setup: SwiftOfficeCore.XMLElement) {
            guard let width = Self.length(setup[attribute: "paperWidth"]), let height = Self.length(setup[attribute: "paperHeight"])
            else { return nil }
            size = OfficeSize(width: width, height: height)
            code = setup[attribute: "paperSize"].flatMap(Int.init)
        }

        /// `ST_PositiveUniversalMeasure`, such as `210mm`. Lengths from an inch to 200 inches are paper.
        private static func length(_ text: String?) -> Length? {
            let units: [String: Double] = ["mm": 72 / 25.4, "cm": 72 / 2.54, "in": 72, "pt": 1, "pc": 12, "pi": 12]
            guard let text = text?.trimmingCharacters(in: .whitespaces), let unit = units[String(text.suffix(2))],
                  let number = Double(text.dropLast(2)), (72...14_400).contains(number * unit) else { return nil }
            return .pt(number * unit)
        }
    }

    /// Points.
    var defaultRowHeight: Double?
    /// In the unit of `Worksheet.columnWidths`.
    var defaultColumnWidth: Double?
    /// What `columnWidths` count, which the default font of the workbook decides.
    var columnWidthUnit = ColumnWidthUnit()
    /// Digits that fit a column without a width of its own.
    var baseColumnWidth = 8.0
    var showsGridLines = false
    var showsHeadings = false
    var isCenteredHorizontally = false
    var isCenteredVertically = false
    var fitsToPage = false
    /// Pages go right before they go down.
    var isOverThenDown = false
    var firstPageNumber: Int?
    /// Rows and columns with a manual page break behind them.
    var rowBreaks: Set<Int> = []
    var columnBreaks: Set<Int> = []
    var headerFooter: SheetHeaderFooter?
    /// Paper that has no code, in points, and the code that the file has beside it: another one set later takes its place.
    var customPaper: CustomPaper?
    /// Columns run from right to left.
    var isRightToLeft = false

    init() {}

    init(_ worksheet: SwiftOfficeCore.XMLElement) {
        let format = worksheet.firstChild(localName: "sheetFormatPr")
        func size(_ name: String, below limit: Double) -> Double? {
            format?[attribute: name].flatMap(Double.init).flatMap { $0 > 0 && $0 < limit ? $0 : nil }
        }
        defaultRowHeight = size("defaultRowHeight", below: 410)
        defaultColumnWidth = size("defaultColWidth", below: 256)
        baseColumnWidth = size("baseColWidth", below: 256) ?? 8

        let options = worksheet.firstChild(localName: "printOptions")
        func option(_ name: String) -> Bool { SpreadsheetXML.flag(options?[attribute: name]) }
        showsGridLines = option("gridLines")
        showsHeadings = option("headings")
        isCenteredHorizontally = option("horizontalCentered")
        isCenteredVertically = option("verticalCentered")

        fitsToPage = SpreadsheetXML.flag(
            worksheet.firstChild(localName: "sheetPr")?.firstChild(localName: "pageSetUpPr")?[attribute: "fitToPage"]
        )
        let setup = worksheet.firstChild(localName: "pageSetup")
        isOverThenDown = setup?[attribute: "pageOrder"] == "overThenDown"
        customPaper = setup.flatMap(CustomPaper.init)
        if SpreadsheetXML.flag(setup?[attribute: "useFirstPageNumber"]) {
            firstPageNumber = setup?[attribute: "firstPageNumber"].flatMap(Int.init).flatMap { (-32_765...32_767).contains($0) ? $0 : nil }
        }
        func breaks(_ name: String) -> Set<Int> {
            Set((worksheet.firstChild(localName: name)?.children(localName: "brk") ?? []).lazy.filter {
                SpreadsheetXML.flag($0[attribute: "man"])
            }.compactMap { $0[attribute: "id"].flatMap(Int.init) }.filter { $0 > 0 })
        }
        rowBreaks = breaks("rowBreaks")
        columnBreaks = breaks("colBreaks")
        headerFooter = SheetHeaderFooter(worksheet)
        let view = worksheet.firstChild(localName: "sheetViews")?.firstChild(localName: "sheetView")
        isRightToLeft = SpreadsheetXML.flag(view?[attribute: "rightToLeft"])
    }
}

/// Reads the references of the print names: `'A, B'!$A$1:$C$9,Data!$E:$F`.
enum PrintReference {
    /// The ranges, or `nil` if any part is not a plain reference. Whole rows and columns span the sheet.
    static func ranges(_ formula: String) -> [CellRange]? {
        guard let tokens = try? FormulaLexer().tokenize(formula) else { return nil }
        var input = tokens[...]
        var result: [CellRange] = []
        while !input.isEmpty {
            if case .sheetPrefix(.single(let name)) = input.first {
                guard !name.isEmpty, !name.contains("[") else { return nil }
                input.removeFirst()
            }
            let start: CellAddress
            let end: CellAddress
            switch input.popFirst() {
            case .cellRef(let first, _, _):
                start = first
                if input.first == .colon {
                    input.removeFirst()
                    guard case .cellRef(let last, _, _) = input.popFirst() else { return nil }
                    end = last
                } else {
                    end = first
                }
            case .rowRange(let first, _, let last, _):
                start = CellAddress(uncheckedRow: first, column: 1)
                end = CellAddress(uncheckedRow: last, column: CellAddress.maxColumn)
            case .columnRange(let first, _, let last, _):
                start = CellAddress(uncheckedRow: 1, column: first)
                end = CellAddress(uncheckedRow: CellAddress.maxRow, column: last)
            default: return nil
            }
            result.append(CellRange(uncheckedStart: start, end: end))
            switch input.popFirst() {
            case .comma: continue
            case .eof: return result
            default: return nil
            }
        }
        return nil
    }
}
