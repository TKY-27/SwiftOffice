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
        var parts = [""]
        var isQuoted = false
        for character in formula {
            if character == "'" { isQuoted.toggle(); continue }
            if isQuoted { continue }
            switch character {
            case ",": parts.append("")
            // What stands before is the name of the sheet.
            case "!": parts[parts.count - 1] = ""
            case "$", " ", "=": break
            default: parts[parts.count - 1].append(character)
            }
        }
        let ranges = parts.map(range)
        return ranges.contains(nil) ? nil : ranges.compactMap { $0 }
    }

    private static func range(_ reference: String) -> CellRange? {
        let ends = reference.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        guard let first = ends.first, let last = ends.last, ends.count <= 2 else { return nil }
        if let top = Int(first), let bottom = Int(last), ends.count == 2 {
            guard (1...CellAddress.maxRow).contains(top), (1...CellAddress.maxRow).contains(bottom) else { return nil }
            return CellRange(
                uncheckedStart: .init(uncheckedRow: top, column: 1), end: .init(uncheckedRow: bottom, column: CellAddress.maxColumn)
            )
        }
        let isColumns = ends.count == 2 && ends.allSatisfy { $0.allSatisfy(\.isLetter) }
        guard let start = try? CellAddress(isColumns ? first + "1" : first),
              let end = try? CellAddress(isColumns ? last + String(CellAddress.maxRow) : last) else { return nil }
        return CellRange(uncheckedStart: start, end: end)
    }
}
