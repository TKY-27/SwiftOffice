import Foundation
import SwiftOfficeCore
import SwiftOfficeRender

private typealias XMLElement = SwiftOfficeCore.XMLElement

/// Share a bounded lookup budget across charts. Only literal A1 references are resolved, never expressions.
final class WorksheetReferences {
    private let sheets: [String: Worksheet]
    private let epoch1904: Bool
    /// Sheets as they were read, by the name that means them now. A name that a second sheet took over is missing. `nil` while
    /// a file is read.
    private let originals: [String: Worksheet]?
    private var remaining: Int
    private var textBytes: Int

    init(sheets: [Worksheet], limits: SecurityLimits, epoch1904: Bool = false, originals: [String: Worksheet]? = nil) {
        self.sheets = Dictionary(sheets.map { ($0.name.lowercased(), $0) }, uniquingKeysWith: { a, _ in a })
        self.epoch1904 = epoch1904
        self.originals = originals
        remaining = limits.maxXMLNodeCount
        textBytes = limits.maxEntryUncompressedSize
    }

    func chartXML(for drawing: WorksheetDrawing, on sheet: Worksheet) throws -> SwiftOfficeCore.XMLElement? {
        guard let input = drawing.chartSource, case .chart(let model) = drawing.content else { return drawing.chartXML }
        let name = input.sheet ?? sheet.name
        guard let target = sheets[name.lowercased()] else {
            throw OfficeError.invalidContent(
                "A chart on sheet '\(sheet.name)' refers to the sheet '\(name)', which does not exist", code: "XLSX_MISSING_SHEET_REFERENCE"
            )
        }
        return try input.linkedXML(model, on: target, epoch1904: epoch1904)
    }

    func chart(_ xml: SwiftOfficeCore.XMLElement, on sheet: Worksheet, rendering: Bool = false) throws -> OfficeChart? {
        let visible = xml.firstChild(localName: "chart")?.firstChild(localName: "plotVisOnly")?[attribute: "val"]
        let skipHidden = rendering && !["0", "false", "off"].contains(visible ?? "1")
        var failure: Error?
        let result = DrawingMLChartReader.read(xml, markGaps: rendering, worksheetValues: { expression, field in
            guard failure == nil else { return nil }
            do {
                var points = try self.points(expression, on: sheet, numeric: field != "cat" && field != "tx",
                                             visibleOnly: skipHidden && field != "tx", mode: .read)
                if field != "cat" || !rendering { points?.numbers = nil }
                // The model shows the format of the chart, and pages that of the cells.
                if !rendering { points?.format = nil }
                return points
            } catch {
                failure = error
                return nil
            }
        })
        if let failure { throw failure }
        return result
    }

    private enum Mode { case read, create, update }

    private func points(
        _ expression: String, on sheet: Worksheet, numeric: Bool, visibleOnly: Bool, mode: Mode
    ) throws -> ChartCells? {
        guard expression.utf8.count <= 1024 else { return nil }
        var text = expression.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("=") { text.removeFirst() }
        guard let input = try? WorksheetChartSource(text), input.ranges.count == 1,
              let target = sheets[(input.sheet ?? sheet.name).lowercased()] else { return nil }
        let area = input.ranges[0]
        guard area.cellCount <= remaining else { throw OfficeError.limitExceeded("Chart reference budget exceeded") }
        remaining -= Int(area.cellCount)
        let original = originals?[target.name.lowercased()]
        // Without an original, the reference meant another sheet in the file, or none.
        var changed = original == nil && (mode == .update || originals != nil), found = false
        var points = ChartCells(numbers: [])
        for row in area.start.row...area.end.row {
            for column in area.start.column...area.end.column {
                let cell = target[row, column]
                if let original, !changed {
                    let old = original[row, column]
                    changed = old?.value != cell?.value || old?.formatCode != cell?.formatCode
                }
                if cell != nil { found = true }
                if visibleOnly && (target.hiddenRows.contains(row) || target.filteredRows.contains(row)
                    || target.hiddenColumns.contains(column)) { continue }
                let value: String
                if let cell, cell.value != .blank {
                    if points.format == nil { points.format = cell.formatCode ?? "General" }
                    if numeric {
                        switch cell.value {
                        case .number(let n): value = SpreadsheetFormat.losslessXMLNumberString(n)
                        case .date(let d): value = SpreadsheetFormat.general(SpreadsheetFormat.serial(d, epoch1904: epoch1904))
                        case .error: value = ""
                        default: value = "0"
                        }
                    } else {
                        value = SpreadsheetFormat.display(cell, epoch1904: epoch1904)
                    }
                } else { value = "" }
                switch cell?.value {
                case nil, .blank: points.numbers?.append("")
                case .number(let number): points.numbers?.append(SpreadsheetFormat.losslessXMLNumberString(number))
                case .date(let date):
                    points.numbers?.append(SpreadsheetFormat.general(SpreadsheetFormat.serial(date, epoch1904: epoch1904)))
                default: points.numbers = nil
                }
                guard value.utf8.count <= textBytes else { throw OfficeError.limitExceeded("Chart reference budget exceeded") }
                textBytes -= value.utf8.count
                points.values.append(value)
            }
        }
        if mode == .update && !changed { return nil }
        if mode == .read && !found && !changed { return nil }
        return points
    }

    /// Leave stale or missing imported caches alone unless a referenced cell actually changed.
    func cachedXML(for drawing: WorksheetDrawing, on sheet: Worksheet) throws -> SwiftOfficeCore.XMLElement? {
        guard var xml = try chartXML(for: drawing, on: sheet) else { return nil }
        let mode: Mode = drawing.chartSource == nil ? .update : .create
        try xml.visitSeries { series in
            for i in series.children.indices {
                guard case .element(var field) = series.children[i],
                      ["tx", "cat", "val", "xVal", "yVal", "bubbleSize"].contains(field.localName),
                      var ref = field.elementChildren.first, ["numRef", "strRef"].contains(ref.localName),
                      let formula = ref.firstChild(localName: "f")?.textContent else { continue }
                let numeric = ref.localName == "numRef"
                guard let data = try points(formula, on: sheet, numeric: numeric, visibleOnly: false, mode: mode) else { continue }
                let key = numeric ? "numCache" : "strCache"
                let prefix = ref.prefix.map { $0 + ":" } ?? ""
                var cache = ref.firstChild(localName: key) ?? XMLElement(prefix + key)
                var children: [XMLElement] = []
                if numeric {
                    children.append(XMLElement(prefix + "formatCode", text: data.format ?? "General"))
                }
                children.append(XMLElement(prefix + "ptCount", [("val", String(data.values.count))]))
                var formats: [Int: String] = [:]
                for point in cache.children(localName: "pt") {
                    if let index = point[attribute: "idx"].flatMap(Int.init) {
                        formats[index] = point[attribute: "formatCode"]
                    }
                }
                for (index, value) in data.values.enumerated() where !value.isEmpty {
                    var point = XMLElement(prefix + "pt", [("idx", String(index))], elements: [XMLElement(prefix + "v", text: value)])
                    if let format = formats[index] { point[attribute: "formatCode"] = format }
                    children.append(point)
                }
                if let ext = cache.firstChild(localName: "extLst") { children.append(ext) }
                cache.children = children.map { .element($0) }
                ref.replaceOrderedChild(key, with: cache, order: ["f": 1, key: 2, "extLst": 3])
                field.replaceOrderedChild(ref.localName, with: ref, order: [:])
                series.children[i] = .element(field)
            }
        }
        return xml
    }
}

extension Workbook {
    func chartReferences(limits: SecurityLimits) -> WorksheetReferences {
        var originals: [String: Worksheet] = [:]
        if let source {
            originals = Dictionary(grouping: source.originals.values) { source.renames.name($0.name).lowercased() }
                .compactMapValues { $0.count == 1 ? $0[0] : nil }
        }
        return WorksheetReferences(sheets: sheets, limits: limits, epoch1904: uses1904DateSystem, originals: originals)
    }

    /// The sheets with the values that their cells give the charts now. JSON has the values of an imported chart only, not
    /// its references.
    func sheetsWithCurrentCharts() throws -> [Worksheet] {
        func isLinked(_ drawing: WorksheetDrawing) -> Bool { drawing.chartXML != nil && drawing.chartSource == nil }
        guard sheets.contains(where: { $0.drawings.contains(where: isLinked) }) else { return sheets }
        let references = chartReferences(limits: source?.limits ?? .standard)
        return try sheets.map { sheet in
            var result = sheet
            for (index, drawing) in sheet.drawings.enumerated() where isLinked(drawing) {
                guard let xml = drawing.chartXML, let chart = try references.chart(xml, on: sheet) else { continue }
                result.drawings[index].content = .chart(chart)
            }
            return result
        }
    }

    /// Resolves chart series for exporters without serializing the workbook or changing its links.
    package func resolvedChartReferences() throws -> Workbook {
        let references = chartReferences(limits: source?.limits ?? .standard)
        var resolved = sheets
        for (index, sheet) in sheets.enumerated() {
            for (position, drawing) in sheet.drawings.enumerated() {
                guard case .chart = drawing.content, let xml = try references.chartXML(for: drawing, on: sheet),
                      let chart = try references.chart(xml, on: sheet) else { continue }
                var updated = drawing
                updated.content = .chart(chart)
                updated.chartSource = drawing.chartSource
                updated.chartXML = xml
                resolved[index].drawings[position] = updated
            }
        }
        var result = self
        result.sheets = resolved
        return result
    }

    mutating func resolveChartRanges(limits: SecurityLimits) throws {
        guard sheets.contains(where: { !$0.drawings.isEmpty }) else { return }
        let references = chartReferences(limits: limits)
        var resolved = sheets
        for (index, sheet) in sheets.enumerated() {
            for (i, drawing) in sheet.drawings.enumerated() {
                if let xml = try references.cachedXML(for: drawing, on: sheet), xml != drawing.chartXML {
                    resolved[index].drawings[i].chartXML = xml
                }
            }
        }
        sheets = resolved
    }
}

extension SwiftOfficeCore.XMLElement {
    mutating func editChild(_ key: String, _ edit: (inout SwiftOfficeCore.XMLElement) throws -> Void) rethrows {
        for i in children.indices {
            guard case .element(var child) = children[i], child.localName == key else { continue }
            try edit(&child)
            children[i] = .element(child)
        }
    }

    mutating func visitSeries(_ edit: (inout SwiftOfficeCore.XMLElement) throws -> Void) rethrows {
        try editChild("chart") { chart in
            try chart.editChild("plotArea") { area in
                for i in area.children.indices {
                    guard case .element(var plot) = area.children[i], plot.localName.hasSuffix("Chart") else { continue }
                    try plot.editChild("ser", edit)
                    area.children[i] = .element(plot)
                }
            }
        }
    }
}
