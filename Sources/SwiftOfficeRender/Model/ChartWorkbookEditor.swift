import struct Foundation.Data
import SwiftOfficeCore

/// Why the workbook of a chart cannot follow a change. The text completes "The workbook of the chart keeps its old data: ".
struct ChartWorkbookProblem: Error {
    let reason: String

    init(_ reason: String) { self.reason = reason }
}

/// Changes cells of a workbook that a chart refers to. All other parts keep their bytes.
struct ChartWorkbookEditor {
    enum Value: Equatable {
        case number(Double)
        /// Becomes a number when the cell already holds one and the text is one.
        case text(String)
        /// An empty cell, and no point in the chart.
        case blank

        static func == (lhs: Self, rhs: Self) -> Bool {
            switch (lhs, rhs) {
            case (.number(let first), .number(let second)): first == second
            case (.text(let first), .text(let second)): first.isExactly(second)
            case (.blank, .blank): true
            default: false
            }
        }
    }

    private struct Sheet {
        let name: String
        let path: String
        var cells: ChartSheetXML
        /// Tables by part.
        var tables: [String: XMLElement]
    }

    private let package: OPCPackage
    private var archive: ZIPArchive
    private let limits: SecurityLimits
    private let workbookPath: String
    private let sheetPaths: [String: (name: String, path: String)]
    private var sheets: [String: Sheet] = [:]
    /// Written cells by sheet, to see which formulas need a new result.
    private var written: [String: [ChartCell: Value]] = [:]
    private let strings: [String]
    /// Number formats by the style of a cell.
    private let formats: [String]
    private let uses1904DateSystem: Bool
    /// Whether the points of a series are below each other. One point alone does not say. `nil` if nothing does.
    var runsDown: Bool?

    init(_ data: Data, limits: SecurityLimits) throws(ChartWorkbookProblem) {
        do {
            archive = try ZIPArchive(data: data, limits: limits)
            package = try OPCPackage(data: data, limits: limits)
        } catch {
            throw ChartWorkbookProblem("it is not an .xlsx file.")
        }
        self.limits = limits
        let main = package.relationships(for: "/").first { !$0.isExternal && $0.type.hasSuffix("/officeDocument") }
        workbookPath = main.map { OPCPackage.resolveTarget($0.target, relativeTo: "/") } ?? "/xl/workbook.xml"
        guard workbookPath.lowercased().hasSuffix(".xml"),
              let root = try? package.xmlPart(workbookPath, limits: limits)?.root, root.localName == "workbook" else {
            throw ChartWorkbookProblem("it is not an .xlsx file.")
        }
        var paths: [String: (String, String)] = [:]
        for sheet in root.firstChild(localName: "sheets")?.children(localName: "sheet") ?? [] {
            let id = sheet.attributes.first { $0.prefix != nil && $0.localName == "id" }?.value
            guard let name = sheet.attribute(localName: "name"),
                  let rel = package.relationships(for: workbookPath).first(where: { $0.id == id && !$0.isExternal }) else { continue }
            paths[name.lowercased()] = (name, OPCPackage.resolveTarget(rel.target, relativeTo: workbookPath))
        }
        sheetPaths = paths
        strings = DrawingMLChartWorkbookCodec.parseSharedStrings(from: package, limits: limits)
        formats = Self.numberFormats(in: try? package.xmlPart("/xl/styles.xml", limits: limits)?.root)
        uses1904DateSystem = DrawingMLChartReader.parseOptionalBool(
            root.firstChild(localName: "workbookPr")?.attribute(localName: "date1904")
        ) == true
    }

    private static func numberFormats(in root: XMLElement?) -> [String] {
        var codes = [
            1: "0", 2: "0.00", 3: "#,##0", 4: "#,##0.00", 9: "0%", 10: "0.00%", 14: "m/d/yyyy", 15: "d-mmm-yy", 16: "d-mmm",
            17: "mmm-yy", 18: "h:mm AM/PM", 19: "h:mm:ss AM/PM", 20: "h:mm", 21: "h:mm:ss", 22: "m/d/yyyy h:mm"
        ]
        for node in root?.firstChild(localName: "numFmts")?.elementChildren ?? [] {
            if let id = node.attribute(localName: "numFmtId").flatMap(Int.init) { codes[id] = node.attribute(localName: "formatCode") }
        }
        return (root?.firstChild(localName: "cellXfs")?.elementChildren ?? []).map {
            $0.attribute(localName: "numFmtId").flatMap(Int.init).flatMap { codes[$0] } ?? "General"
        }
    }

    // MARK: What the chart shows

    /// Whether a cell holds what the chart showed there. Nobody has seen another value, so it must not be replaced.
    private func isShown(_ value: Value, _ content: ChartSheetXML.Content) -> Bool {
        // A chart can hold a line break as a space.
        func oneLine(_ text: String) -> String {
            String(text.map { $0.isNewline ? " " : $0 }).replacing("_x000a_", with: " ").replacing("_x000A_", with: " ")
        }
        func squeezed(_ text: String) -> String { String(text.filter { !$0.isWhitespace }) }
        // Files hold 15 to 17 digits, so one of the two can be the other one with fewer digits.
        func isSame(_ a: Double, _ b: Double) -> Bool {
            a == b || a == DrawingMLChartWriter.rounded15(b) || b == DrawingMLChartWriter.rounded15(a)
        }
        switch (value, content) {
        // Charts draw blanks as zero. They do so with texts too, but such a text says something that the chart does not show.
        case (.blank, .empty): return true
        case (.blank, .text(let text)): return text.isEmpty
        case (.blank, .number): return false
        case (.number(let value), .empty): return value == 0
        case (.number(let value), .text(let text)): return value == 0 && text.isEmpty
        case (.number(let value), .number(let number, _)): return isSame(value, number)
        case (.text(let text), .empty): return text.isEmpty
        case (.text(let text), .text(let other)): return oneLine(text) == oneLine(other)
        case (.text(let text), .number(let number, let style)):
            if let value = Double(text) { return isSame(value, number) }
            let format = formats.indices.contains(style) ? formats[style] : "General"
            return squeezed(ChartLabel.text(number, format: format, uses1904DateSystem: uses1904DateSystem)) == squeezed(text)
        case (_, .other): return false
        }
    }

    /// Refuses the change when a written cell is also shown elsewhere in the chart, with another value.
    func checkAgrees(_ formula: String, with points: [String]) throws(ChartWorkbookProblem) {
        guard let range = try? ChartRange(formula), let cells = written[range.sheet.lowercased()] else { return }
        let isDown = range.columns.count == 1 && range.rows.count > 1 || range.rows.count == points.count
        for (cell, value) in cells where range.contains(cell) {
            // Only the last level of categories is next to the axis.
            guard cell.column == range.columns.upperBound || !isDown, cell.row == range.rows.upperBound || isDown else { continue }
            let index = isDown ? cell.row - range.rows.lowerBound : cell.column - range.columns.lowerBound
            let text = switch value {
            case .number(let number): DrawingMLChartWriter.formatNumericValue(number)
            case .text(let text): text
            case .blank: ""
            }
            guard points.indices.contains(index),
                  points[index] == text || Double(points[index]) == Double(text) && Double(text) != nil else {
                throw ChartWorkbookProblem("another part of the chart also shows the cell \(cell).")
            }
        }
    }

    // MARK: Cells

    /// Writes the values that differ into the cells of a reference and gives the reference for all of `new`.
    ///
    /// Where the cells have other data than the chart showed, somebody changed them since. Which of the two is right cannot
    /// be told, so nothing is written. A new point needs an empty cell for the same reason.
    /// `sourceCount` is the number of points that the chart had in its own copy of the data.
    mutating func write(
        _ new: [Value], over old: [Value], at formula: String, sourceCount: Int
    ) throws(ChartWorkbookProblem) -> String {
        var range = try ChartRange(formula)
        let key = try open(range.sheet)
        guard var sheet = sheets[key] else { return formula }
        // Categories in several levels take several columns. The last one holds the labels next to the axis.
        let isBlock = range.rows.count > 1 && range.columns.count > 1
        let isPoint = range.rows.count == 1 && range.columns.count == 1
        if isPoint, new.count > 1, runsDown == nil { throw ChartWorkbookProblem("it is not clear where a second point goes.") }
        let isDown = isBlock ? range.rows.count == sourceCount : isPoint ? runsDown ?? true : range.columns.count == 1
        let count = isDown ? range.rows.count : range.columns.count
        guard count >= sourceCount, count == sourceCount || !sheet.cells.hidesAny(of: range) else {
            throw ChartWorkbookProblem("the chart leaves out some cells of \(formula).")
        }
        func cell(_ index: Int) -> ChartCell {
            isDown
                ? ChartCell(row: range.rows.lowerBound + index, column: range.columns.upperBound)
                : ChartCell(row: range.rows.upperBound, column: range.columns.lowerBound + index)
        }
        for index in new.indices where index >= old.count || new[index] != old[index] {
            let target = cell(index)
            guard target.isOnSheet else { throw ChartWorkbookProblem("the data does not fit on the worksheet.") }
            // Series share their categories, and each of them brings the same change.
            if let known = written[key]?[target], known == new[index] { continue }
            try sheet.cells.checkCanWrite(target, isNew: index >= old.count)
            if index >= old.count, sheet.cells.isOccupied(target) {
                throw ChartWorkbookProblem("the cell \(target) next to the data is not empty.")
            }
            if index < old.count, written[key]?[target] == nil,
               !isShown(old[index], sheet.cells.content(of: target, strings: strings)) {
                throw ChartWorkbookProblem("the cell \(target) has other data than the chart.")
            }
            if index >= count, sheet.tables.values.contains(where: { ChartTable($0).totalsContain(target) }) {
                throw ChartWorkbookProblem("the total row of a table follows the data.")
            }
            try set(new[index], at: target, like: index > 0 ? cell(index - 1) : nil, in: &sheet)
            written[key, default: [:]][target] = new[index]
        }
        if new.count > count || new.count < sourceCount {
            let end = cell(max(0, new.count - 1))
            for (path, table) in sheet.tables {
                sheet.tables[path] = ChartTable(table).extended(from: range, to: end).element
            }
            range = isDown
                ? range.with(rows: range.rows.lowerBound...end.row)
                : range.with(columns: range.columns.lowerBound...end.column)
        }
        sheets[key] = sheet
        return range.formula
    }

    /// Puts a series behind the others, in the next column (or row) after `neighbor`, and gives the references for its
    /// name and its values. `span` is the reference of the neighbour's values and `header` that of its name.
    mutating func append(
        name: String, values: [Value], behind span: String, header: String, others: [String]
    ) throws(ChartWorkbookProblem) -> (name: String, values: String) {
        let range = try ChartRange(span), title = try ChartRange(header)
        guard range.sheet.lowercased() == title.sheet.lowercased(), title.rows.count == 1, title.columns.count == 1 else {
            throw ChartWorkbookProblem("the names of the series are not next to their values.")
        }
        var isDown = range.rows.count > 1 || range.columns.count == 1
        if range.rows.count == 1, range.columns.count == 1 { isDown = runsDown ?? (title.columns == range.columns) }
        var last = isDown ? range.columns.upperBound : range.rows.upperBound
        for other in others {
            let other = try ChartRange(other)
            guard other.sheet.lowercased() == range.sheet.lowercased() else {
                throw ChartWorkbookProblem("the series are on several worksheets.")
            }
            last = max(last, isDown ? other.columns.upperBound : other.rows.upperBound)
        }
        let next = last + 1, count = max(values.count, 1)
        let newTitle = isDown ? title.with(columns: next...next) : title.with(rows: next...next)
        let newRange = isDown
            ? range.with(rows: range.rows.lowerBound...(range.rows.lowerBound + count - 1)).with(columns: next...next)
            : range.with(columns: range.columns.lowerBound...(range.columns.lowerBound + count - 1)).with(rows: next...next)
        let key = try open(range.sheet)
        guard var sheet = sheets[key] else { return (header, span) }
        guard newTitle.end.isOnSheet, newRange.end.isOnSheet else {
            throw ChartWorkbookProblem("the data does not fit on the worksheet.")
        }
        for cell in newTitle.cells + newRange.cells {
            try sheet.cells.checkCanWrite(cell, isNew: true)
            guard !sheet.cells.isOccupied(cell), !sheet.tables.values.contains(where: { ChartTable($0).contains(cell) }) else {
                throw ChartWorkbookProblem("the cell \(cell) next to the data is not empty.")
            }
        }
        for (path, table) in sheet.tables {
            sheet.tables[path] = try ChartTable(table).appending(name, at: newTitle.end, beside: title.end, isDown: isDown).element
        }
        let offset = isDown ? (row: 0, column: -1) : (row: -1, column: 0)
        for (cell, value) in zip(newTitle.cells + newRange.cells, [.text(name)] + values) {
            let neighbor = ChartCell(row: cell.row + offset.row, column: cell.column + offset.column)
            sheet.cells.set(value, at: cell, like: neighbor)
            written[key, default: [:]][cell] = value
        }
        sheets[key] = sheet
        return (newTitle.formula, newRange.formula)
    }

    private mutating func set(
        _ value: Value, at cell: ChartCell, like neighbor: ChartCell?, in sheet: inout Sheet
    ) throws(ChartWorkbookProblem) {
        var value = value
        for (path, element) in sheet.tables {
            var table = ChartTable(element)
            guard let old = table.header(at: cell) else { continue }
            // The names of table columns are texts, and Excel repairs a file in which name and cell differ.
            if case .number(let number) = value { value = .text(DrawingMLChartWriter.formatNumericValue(number)) }
            guard case .text(let name) = value else { continue }
            guard !formulasUse(column: old) else {
                throw ChartWorkbookProblem("a formula uses the table column \(old).")
            }
            try table.rename(cell, to: name)
            sheet.tables[path] = table.element
            sheet.cells.set(value, at: cell, like: neighbor, keepsText: true)
            return
        }
        sheet.cells.set(value, at: cell, like: neighbor)
    }

    private mutating func open(_ name: String) throws(ChartWorkbookProblem) -> String {
        let key = name.lowercased()
        if sheets[key] != nil { return key }
        guard let (name, path) = sheetPaths[key], let root = try? package.xmlPart(path, limits: limits)?.root,
              let cells = ChartSheetXML(root) else {
            throw ChartWorkbookProblem("it has no worksheet \(name).")
        }
        var tables: [String: XMLElement] = [:]
        var hasPivotTable = false
        for rel in package.relationships(for: path) where !rel.isExternal {
            let target = OPCPackage.resolveTarget(rel.target, relativeTo: path)
            if rel.type.hasSuffix("/table") { tables[target] = try? package.xmlPart(target, limits: limits)?.root }
            if rel.type.hasSuffix("/pivotTable") { hasPivotTable = true }
        }
        guard !hasPivotTable else { throw ChartWorkbookProblem("its data comes from a pivot table.") }
        sheets[key] = Sheet(name: name, path: path, cells: cells, tables: tables)
        return key
    }

    /// Whether a formula names a table column. Excel ignores case there and puts `'` before some characters.
    private func formulasUse(column: String) -> Bool {
        func plain(_ text: String) -> String {
            text.replacing("_x000a_", with: "\n").replacing("_x000A_", with: "\n").lowercased().filter { !$0.isWhitespace && $0 != "'" }
        }
        let name = plain(column)
        func isUsed(in node: XMLElement) -> Bool {
            if node.elementChildren.isEmpty {
                let text = plain(node.textContent)
                return text.contains("[" + name) || text.contains("@" + name)
            }
            // Cells without a formula cannot name anything.
            return node.elementChildren.contains { !["v", "is"].contains($0.localName) && isUsed(in: $0) }
        }
        return package.partPaths.contains { path in
            guard path.contains("/worksheets/") || path.contains("/tables/") || path == workbookPath,
                  let root = try? package.xmlPart(path, limits: limits)?.root else { return false }
            return isUsed(in: root)
        }
    }

    // MARK: Saving

    /// The workbook with the changes, or `nil` when nothing was written.
    mutating func save() throws(ChartWorkbookProblem) -> Data? {
        guard !written.isEmpty else { return nil }
        var parts: [String: XMLElement] = [:]
        for sheet in sheets.values {
            parts[sheet.path] = sheet.cells.element
            for (path, table) in sheet.tables { parts[path] = table }
        }
        if needsCalculation(), var root = try? package.xmlPart(workbookPath, limits: limits)?.root {
            Self.requestCalculation(in: &root)
            parts[workbookPath] = root
        }
        do {
            for index in archive.entries.indices {
                let path = OPCPackage.normalizePartPath(OPCPackage.percentDecodePath(archive.entries[index].path))
                guard let root = parts[path], try package.xmlPart(path, limits: limits)?.root != root else { continue }
                archive.entries[index] = ZIPEntry(
                    path: archive.entries[index].path, data: try XMLWriter.serialize(XMLDocument(root: root))
                )
            }
            return try archive.serialize(limits: limits)
        } catch {
            throw ChartWorkbookProblem("it cannot be written.")
        }
    }

    /// Whether a formula reads a cell that was written. Its stored result is then no longer right.
    private func needsCalculation() -> Bool {
        let names = Set((try? package.xmlPart(workbookPath, limits: limits)?.root.firstChild(localName: "definedNames")?
            .elementChildren.compactMap { $0.attribute(localName: "name")?.lowercased() }) ?? [])
        for (key, (_, path)) in sheetPaths {
            guard let root = try? package.xmlPart(path, limits: limits)?.root else { continue }
            let rows = root.firstChild(localName: "sheetData")?.elementChildren ?? []
            for formula in rows.lazy.flatMap(\.elementChildren).compactMap({ $0.firstChild(localName: "f") }) {
                let isShared = formula.attribute(localName: "t") != nil
                for reference in ChartFormula.references(in: formula.textContent) {
                    guard let cells = written[reference.sheet?.lowercased() ?? key] else { continue }
                    if isShared || names.contains(reference.text.lowercased()) || reference.text.hasSuffix("[") { return true }
                    if let range = ChartFormula.range(reference.text), cells.keys.contains(where: range) { return true }
                }
            }
        }
        return false
    }

    private static func requestCalculation(in root: inout XMLElement) {
        if let index = root.childIndex("calcPr"), case .element(var node) = root.children[index] {
            node[attribute: "fullCalcOnLoad"] = "1"
            root.children[index] = .element(node)
            return
        }
        let before = ["sheets", "functionGroups", "externalReferences", "definedNames"]
        let index = root.children.lastIndex { if case .element(let node) = $0 { before.contains(node.localName) } else { false } }
        let name = (root.prefix.map { $0 + ":" } ?? "") + "calcPr"
        root.children.insert(.element(XMLElement(name, [("fullCalcOnLoad", "1")])), at: index.map { $0 + 1 } ?? 0)
    }
}

// MARK: - References

struct ChartCell: Hashable, CustomStringConvertible {
    let row: Int
    let column: Int

    var isOnSheet: Bool { row <= 1_048_576 && column <= 16_384 }
    var description: String { DrawingMLChartWriter.excelColumnName(for: column - 1) + String(row) }

    init(row: Int, column: Int) {
        self.row = row
        self.column = column
    }

    init?(_ text: some StringProtocol) {
        guard let cell = DrawingMLChartWorkbookCodec.parseCellRef(String(text).replacing("$", with: "")) else {
            return nil
        }
        self.init(row: cell.row, column: cell.col)
    }
}

/// One block of cells on one worksheet, such as `Sheet1!$B$2:$B$5`.
struct ChartRange {
    let sheet: String
    /// The name as written, with its quotation marks.
    private let prefix: String
    private(set) var rows: ClosedRange<Int>
    private(set) var columns: ClosedRange<Int>

    init(_ formula: String, defaultSheet: String? = nil) throws(ChartWorkbookProblem) {
        var text = formula.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("("), text.hasSuffix(")") { text = String(text.dropFirst().dropLast()) }
        let name: String
        if let mark = text.lastIndex(of: "!") {
            prefix = String(text[...mark])
            let raw = text[..<mark].trimmingCharacters(in: .whitespaces)
            if raw.hasPrefix("'"), raw.hasSuffix("'"), raw.count > 1 {
                name = String(raw.dropFirst().dropLast()).replacing("''", with: "'")
            } else {
                guard !raw.contains(","), !raw.contains("'") else { throw ChartWorkbookProblem("\(formula) is not a block of cells.") }
                name = raw
            }
            text = text[text.index(after: mark)...].trimmingCharacters(in: .whitespaces)
        } else if let defaultSheet {
            prefix = ""
            name = defaultSheet
        } else {
            throw ChartWorkbookProblem("\(formula) is not a block of cells.")
        }
        guard !name.isEmpty else { throw ChartWorkbookProblem("\(formula) is not a block of cells.") }
        guard !name.contains("[") else { throw ChartWorkbookProblem("\(formula) is in another file.") }
        guard !name.contains(":") else { throw ChartWorkbookProblem("\(formula) covers several worksheets.") }
        let ends = text.split(separator: ":", omittingEmptySubsequences: false)
        guard ends.count < 3, let first = ends.first.flatMap(ChartCell.init), let last = ends.last.flatMap(ChartCell.init) else {
            throw ChartWorkbookProblem("\(formula) is not a block of cells.")
        }
        sheet = name
        rows = min(first.row, last.row)...max(first.row, last.row)
        columns = min(first.column, last.column)...max(first.column, last.column)
    }

    var start: ChartCell { ChartCell(row: rows.lowerBound, column: columns.lowerBound) }
    var end: ChartCell { ChartCell(row: rows.upperBound, column: columns.upperBound) }
    func contains(_ cell: ChartCell) -> Bool { rows.contains(cell.row) && columns.contains(cell.column) }
    var cells: [ChartCell] { rows.flatMap { row in columns.map { ChartCell(row: row, column: $0) } } }

    var formula: String {
        func absolute(_ row: Int, _ column: Int) -> String { "$\(DrawingMLChartWriter.excelColumnName(for: column - 1))$\(row)" }
        let first = absolute(rows.lowerBound, columns.lowerBound), last = absolute(rows.upperBound, columns.upperBound)
        return prefix + (first == last ? first : "\(first):\(last)")
    }

    func with(rows: ClosedRange<Int>? = nil, columns: ClosedRange<Int>? = nil) -> Self {
        var copy = self
        copy.rows = rows ?? self.rows
        copy.columns = columns ?? self.columns
        return copy
    }
}

/// Finds what a formula refers to, well enough to say whether it can depend on a cell.
enum ChartFormula {
    static func references(in formula: String) -> [(sheet: String?, text: String)] {
        var result: [(sheet: String?, text: String)] = []
        var token = "", sheet: String?
        func isPart(_ character: Character) -> Bool { character.isLetter || character.isNumber || "_.$:\\".contains(character) }
        func finish() {
            if !token.isEmpty { result.append((sheet, token)) }
            token = ""
            sheet = nil
        }
        var rest = formula[...]
        while let character = rest.popFirst() {
            switch character {
            case "\"":
                finish()
                rest = rest.drop { $0 != "\"" }.dropFirst()
            case "'":
                finish()
                var name = ""
                while let next = rest.popFirst() {
                    if next == "'" {
                        guard rest.first == "'" else { break }
                        rest.removeFirst()
                    }
                    name.append(next)
                }
                sheet = name
            case "!":
                if !token.isEmpty { sheet = token }
                token = ""
            case "[":
                token.append(character)
                finish()
            case _ where isPart(character):
                token.append(character)
            default:
                finish()
            }
        }
        finish()
        return result
    }

    /// `A1`, `A1:B2`, `A:B` or `1:2` as a test for cells.
    static func range(_ text: String) -> ((ChartCell) -> Bool)? {
        let ends = text.replacing("$", with: "").split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        guard ends.count < 3, let first = ends.first, let last = ends.last else { return nil }
        if let first = ChartCell(first), let last = ChartCell(last) {
            let rows = min(first.row, last.row)...max(first.row, last.row)
            let columns = min(first.column, last.column)...max(first.column, last.column)
            return { rows.contains($0.row) && columns.contains($0.column) }
        }
        guard ends.count == 2 else { return nil }
        if let first = Int(first), let last = Int(last) { return { (min(first, last)...max(first, last)).contains($0.row) } }
        if let first = ChartCell(first + "1"), let last = ChartCell(last + "1") {
            return { (min(first.column, last.column)...max(first.column, last.column)).contains($0.column) }
        }
        return nil
    }
}
