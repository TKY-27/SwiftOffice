import Foundation
import SwiftOfficeCore
import SwiftOfficeRender

private typealias XMLElement = SwiftOfficeCore.XMLElement

extension Worksheet {
    /// Plots a rectangle such as "A1:C5" or "'Sales data'!A1:C5". The chart follows its cells. Saving and drawing
    /// look up the source sheet, which can be added later. Call Workbook.recalculate() after changing formula inputs.
    ///
    /// Separate columns are written as in Excel, such as "A1:A13,D1:D13". They must cover the same rows, or the same
    /// columns with seriesInRows.
    ///
    /// Each column is a series. With at least two rows, a table header or a top row containing only text and blanks
    /// with at least one nonnumeric label supplies the names. This test skips the first cell if there are several
    /// columns. The first of several columns supplies categories when it contains text or dates without ordinary
    /// numbers, or when the top-left header is empty. A pie uses the first series. Scatter charts use
    /// the first column for X if present, and bubble charts need X followed by pairs of Y and size columns.
    /// With seriesInRows the same rules apply after exchanging rows and columns.
    public mutating func addChart(
        _ kind: ChartKind, from reference: String, title: String? = nil, at anchor: String,
        seriesInRows: Bool = false, size: OfficeSize = .init(width: .pt(360), height: .pt(216)),
        altText: String? = nil
    ) throws {
        let input = try WorksheetChartSource(reference, seriesInRows: seriesInRows)
        try addChart(kind, source: input, title: title, at: CellAddress(anchor), size: size, altText: altText)
    }

    /// Plots cells of this sheet using the same layout rules as the A1 overload.
    public mutating func addChart(
        _ kind: ChartKind, from range: CellRange, title: String? = nil, at anchor: CellAddress,
        seriesInRows: Bool = false, size: OfficeSize = .init(width: .pt(360), height: .pt(216)),
        altText: String? = nil
    ) throws {
        let input = WorksheetChartSource(sheet: nil, ranges: [range], seriesInRows: seriesInRows)
        try addChart(kind, source: input, title: title, at: anchor, size: size, altText: altText)
    }

    /// Plots a typed range at a cell specified in A1 notation.
    public mutating func addChart(
        _ kind: ChartKind, from range: CellRange, title: String? = nil, at anchor: String,
        seriesInRows: Bool = false, size: OfficeSize = .init(width: .pt(360), height: .pt(216)),
        altText: String? = nil
    ) throws {
        try addChart(
            kind, from: range, title: title, at: CellAddress(anchor), seriesInRows: seriesInRows, size: size, altText: altText
        )
    }

    private mutating func addChart(
        _ kind: ChartKind, source: WorksheetChartSource, title: String?, at anchor: CellAddress, size: OfficeSize,
        altText: String?
    ) throws {
        try source.checkSize(for: kind)
        let chart = OfficeChart(kind, title: title, series: [])
        var drawing = WorksheetDrawing(from: anchor, size: size, altText: altText, content: .chart(chart), isAuthored: true)
        drawing.chartSource = source
        drawings.append(drawing)
    }
}

/// A newly created chart can refer to a sheet that has not yet been added.
struct WorksheetChartSource: Hashable, Codable, Sendable {
    var sheet: String?
    /// Side by side in the chart, and all equally high.
    let ranges: [CellRange]
    let seriesInRows: Bool

    private var width: Int { ranges.reduce(0) { $0 + breadth(of: $1) } }
    private var height: Int { seriesInRows ? ranges[0].columnCount : ranges[0].rowCount }

    private func breadth(of range: CellRange) -> Int { seriesInRows ? range.rowCount : range.columnCount }

    func checkSize(for kind: ChartKind) throws {
        guard Int64(width) * Int64(height) <= SecurityLimits.standard.maxXMLNodeCount else {
            throw OfficeError.limitExceeded("Chart reference budget exceeded")
        }
        if kind == .bubble && (width < 3 || width.isMultiple(of: 2)) {
            throw OfficeError.invalidCell("Bubble charts need X followed by pairs of Y and size ranges")
        }
    }

    private func address(_ row: Int, _ column: Int) -> CellAddress {
        var (range, column) = (ranges[0], column)
        for next in ranges.dropFirst() where column >= breadth(of: range) {
            column -= breadth(of: range)
            range = next
        }
        return CellAddress(uncheckedRow: range.start.row + (seriesInRows ? column : row),
                           column: range.start.column + (seriesInRows ? row : column))
    }

    private func hasHeaders(in sheet: Worksheet) -> Bool {
        guard height > 1 else { return false }
        if !seriesInRows, sheet.tables.contains(where: { table in
            table.hasHeaderRow && ranges.allSatisfy {
                table.range.start.row == $0.start.row && table.range.contains($0.start) && table.range.end.column >= $0.end.column
            }
        }) { return true }
        var label = false
        for i in (width > 1 ? 1 : 0)..<width {
            let cell = sheet[address(0, i)]
            switch cell?.value {
            case .text(let text): label = label || (!text.isEmpty && Double(text) == nil)
            case nil, .blank: if cell?.formula != nil { return false }
            default: return false
            }
        }
        return label
    }

    private func categoryType(in sheet: Worksheet, start: Int) -> String? {
        guard width > 1 else { return nil }
        let corner = sheet[ranges[0].start]?.value ?? .blank
        let explicit = start == 1 && (corner == .blank || corner == .text(""))
        var numeric = false, text = false
        for row in start..<height {
            let cell = sheet[address(row, 0)]
            switch cell?.value {
            case .text: text = true
            case .date: numeric = true
            case .number:
                if !explicit && !SpreadsheetFormat.isDate(cell?.formatCode) { return nil }
                numeric = true
            default: continue
            }
        }
        if text { return "strRef" }
        if numeric { return "numRef" }
        return explicit ? "strRef" : nil
    }

    /// Use the shared writer for the plot and axes. Supply the cell links before filling their caches.
    func linkedXML(_ model: OfficeChart, on target: Worksheet, epoch1904: Bool) throws -> SwiftOfficeCore.XMLElement {
        try checkSize(for: model.kind)
        let start = hasHeaders(in: target) ? 1 : 0
        let xy = [.scatter, .scatterLines, .bubble].contains(model.kind)
        let category = xy ? (width > 1 ? "numRef" : nil) : categoryType(in: target, start: start)
        let first = category == nil ? 0 : 1
        let step = model.kind == .bubble ? 2 : 1
        let count = model.kind == .pie ? 1 : (width - first) / step
        guard (1...255).contains(count) else { throw OfficeError.invalidCell("A chart needs 1 to 255 series") }
        let prefix = ExcelNameNormalizer.formatSheetPrefix(.single(target.name))
        func link(_ column: Int, header: Bool = false) -> String {
            let a = address(header ? 0 : start, column).formattedA1(isColumnAbsolute: true, isRowAbsolute: true)
            let b = address(height - 1, column).formattedA1(isColumnAbsolute: true, isRowAbsolute: true)
            return prefix + (header || a == b ? a : a + ":" + b)
        }
        var chart = model
        // A single point is enough to obtain the series structure, independent of range length.
        chart.series = Array(repeating: ChartSeries(name: "", values: [0]), count: count)
        chart.categories = category == nil || xy ? [] : [""]
        var xml = DrawingMLChartWriter.buildChartDocument(for: chart, workbookRelId: nil).root
        if epoch1904 {
            xml.replaceOrderedChild("date1904", with: XMLElement("c:date1904", [("val", "1")]), order: ["date1904": 1])
        }
        var column = first
        xml.visitSeries { series in
            defer { column += step }
            func bind(_ field: String, _ type: String, _ formula: String?) {
                let replacement = formula.map { value in
                    XMLElement("c:" + field, elements: [
                        XMLElement("c:" + type, elements: [XMLElement("c:f", text: value)])
                    ])
                }
                series.replaceOrderedChild(field, with: replacement, order: [:])
            }
            bind("tx", "strRef", start == 1 ? link(column, header: true) : nil)
            if let category { bind(xy ? "xVal" : "cat", category, link(0)) }
            if xy && category == nil { bind("xVal", "numRef", nil) }
            bind(xy ? "yVal" : "val", "numRef", link(column))
            if model.kind == .bubble { bind("bubbleSize", "numRef", link(column + 1)) }
        }
        return xml
    }
}

extension WorksheetChartSource {
    init(_ expression: String, seriesInRows: Bool = false) throws {
        var parts = [""], isQuoted = false
        for character in expression {
            if character == "'" { isQuoted.toggle() }
            if character == ",", !isQuoted { parts.append("") } else { parts[parts.count - 1].append(character) }
        }
        let areas = try parts.map { try Self.area(String($0.trimmingCharacters(in: .whitespaces))) }
        guard areas.allSatisfy({ $0.sheet?.lowercased() == areas[0].sheet?.lowercased() }) else {
            throw OfficeError.invalidCell("The ranges of a chart must be on one sheet: \(expression)")
        }
        self.init(sheet: areas[0].sheet, ranges: areas.map(\.range), seriesInRows: seriesInRows)
        let isAligned = ranges.allSatisfy {
            seriesInRows ? ($0.start.column, $0.end.column) == (ranges[0].start.column, ranges[0].end.column)
                : ($0.start.row, $0.end.row) == (ranges[0].start.row, ranges[0].end.row)
        }
        guard isAligned else {
            throw OfficeError.invalidCell("The ranges of a chart must cover the same \(seriesInRows ? "columns" : "rows"): \(expression)")
        }
    }

    private static func area(_ expression: String) throws -> (sheet: String?, range: CellRange) {
        var name: String?
        var part = expression[...]
        if let bang = part.lastIndex(of: "!") {
            var raw = String(part[..<bang])
            if raw.hasPrefix("'") && raw.hasSuffix("'") {
                raw = String(raw.dropFirst().dropLast()).replacingOccurrences(of: "''", with: "'")
            }
            guard !raw.isEmpty, !raw.contains("["), !raw.contains(":"), raw.utf16.count <= 31 else {
                throw OfficeError.invalidAddress(expression)
            }
            name = raw
            part = part[part.index(after: bang)...]
        }
        let text = String(part)
        return (name, try CellRange(text.contains(":") ? text : text + ":" + text).normalized)
    }
}
