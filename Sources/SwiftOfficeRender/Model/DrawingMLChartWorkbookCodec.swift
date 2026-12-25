import Foundation
import SwiftOfficeCore

package struct ChartSeriesColumns: Sendable {
    package let xColumn: Int
    package let yColumn: Int
    package let bubbleColumn: Int?
}

package enum DrawingMLChartWorkbookCodec {
    private typealias XMLDocument = SwiftOfficeCore.XMLDocument
    private typealias XMLElement = SwiftOfficeCore.XMLElement

    private static let maxExcelColumn = 16_384
    private static let maxExcelRow = 1_048_576
    private static let spreadsheetNS = "http://schemas.openxmlformats.org/spreadsheetml/2006/main"
    private static let worksheetRelType = "http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet"
    private static let stylesRelType = "http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles"
    private static let workbookCT = "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"
    private static let worksheetCT = "application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"
    private static let stylesCT = "application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml"

    /// Computes zero-based column assignments for each series so `<c:f>` formulas and `sheet1.xml` always match,
    /// including when multi-series XY scatter or bubble charts carry distinct `xValues` per series.
    package static func columnLayout(for chart: OfficeChart) -> (hasDistinctXY: Bool, columns: [ChartSeriesColumns]) {
        let isXY = chart.kind == .scatter || chart.kind == .scatterLines || chart.kind == .bubble
        if !isXY {
            let cols = chart.series.indices.map { idx in
                ChartSeriesColumns(xColumn: 0, yColumn: 1 + idx, bubbleColumn: nil)
            }
            return (false, cols)
        }

        let explicitXLists = chart.series.compactMap { ser -> [Double]? in
            guard let xv = ser.xValues, !xv.isEmpty else { return nil }
            return xv
        }
        let hasDistinctXY: Bool
        if explicitXLists.count > 1, let first = explicitXLists.first {
            hasDistinctXY = explicitXLists.dropFirst().contains { $0 != first } || explicitXLists.count != chart.series.count
        } else {
            hasDistinctXY = false
        }

        if hasDistinctXY {
            let step = chart.kind == .bubble ? 3 : 2
            let cols = chart.series.indices.map { idx in
                let base = idx * step
                return ChartSeriesColumns(
                    xColumn: base,
                    yColumn: base + 1,
                    bubbleColumn: chart.kind == .bubble ? base + 2 : nil
                )
            }
            return (true, cols)
        } else {
            let step = chart.kind == .bubble ? 2 : 1
            let cols = chart.series.indices.map { idx in
                let yCol = 1 + idx * step
                return ChartSeriesColumns(
                    xColumn: 0,
                    yColumn: yCol,
                    bubbleColumn: chart.kind == .bubble ? yCol + 1 : nil
                )
            }
            return (false, cols)
        }
    }

    // MARK: - ECMA-376 Chart Workbook Builder

    private enum CellPayload {
        case string(Int)
        case number(Double)
    }

    private struct WorksheetGridAccumulator {
        var sharedStrings: [String] = []
        var sharedIndexByString: [String: Int] = [:]
        var rowsByNumber: [Int: [(Int, CellPayload)]] = [:]

        mutating func intern(_ text: String) -> CellPayload {
            if let existing = sharedIndexByString[text] {
                return .string(existing)
            }
            let idx = sharedStrings.count
            sharedStrings.append(text)
            sharedIndexByString[text] = idx
            return .string(idx)
        }

        mutating func setCell(row: Int, col: Int, _ payload: CellPayload) {
            rowsByNumber[row, default: []].append((col, payload))
        }
    }

    package static func buildWorkbookData(
        for chart: OfficeChart,
        isReproducible: Bool = true,
        limits: SecurityLimits = .standard
    ) throws(OfficeError) -> Data {
        let (hasDistinctXY, layout) = columnLayout(for: chart)
        let maxColUsed = layout.map { max($0.yColumn, $0.bubbleColumn ?? 0) }.max() ?? 1
        let maxValRows = chart.series.map(\.values.count).max() ?? 0
        guard maxColUsed + 1 <= maxExcelColumn,
              chart.categories.count + 1 <= maxExcelRow,
              maxValRows + 1 <= maxExcelRow else {
            throw .limitExceeded("Chart data exceeds the Excel worksheet grid")
        }

        var grid = WorksheetGridAccumulator()
        let isXY = chart.kind == .scatter || chart.kind == .scatterLines || chart.kind == .bubble
        if isXY {
            if hasDistinctXY {
                populateDistinctXYCells(chart: chart, layout: layout, into: &grid)
            } else {
                populateSharedXYCells(chart: chart, layout: layout, maxValRows: maxValRows, into: &grid)
            }
        } else {
            populateCategoryCells(chart: chart, layout: layout, into: &grid)
        }

        let sheetRoot = buildWorksheetRootElement(grid: grid, maxColUsed: maxColUsed)

        var package = OPCPackage()
        package.addRelationship(
            from: "/",
            type: OPCRelationshipTypes.officeDocument,
            target: "xl/workbook.xml",
            preferredId: "rId1"
        )
        let sheetRelId = package.addRelationship(
            from: "xl/workbook.xml",
            type: worksheetRelType,
            target: "worksheets/sheet1.xml",
            preferredId: "rId1"
        )
        _ = package.addRelationship(
            from: "xl/workbook.xml",
            type: stylesRelType,
            target: "styles.xml",
            preferredId: "rId2"
        )

        let workbookRoot = XMLElement(
            "workbook",
            [("xmlns", spreadsheetNS), ("xmlns:r", OPCNamespaces.relationships)],
            elements: [
                XMLElement("sheets", elements: [
                    XMLElement("sheet", [("name", "Sheet1"), ("sheetId", "1"), ("r:id", sheetRelId)])
                ])
            ]
        )

        let stylesRoot = buildMinimalStylesElement()
        try package.setXMLPart("xl/workbook.xml", contentType: workbookCT, document: XMLDocument(root: workbookRoot))
        try package.setXMLPart("xl/styles.xml", contentType: stylesCT, document: XMLDocument(root: stylesRoot))
        try package.setXMLPart("xl/worksheets/sheet1.xml", contentType: worksheetCT, document: XMLDocument(root: sheetRoot))

        return try package.serialize(isReproducible: isReproducible, limits: limits)
    }

    private static func populateDistinctXYCells(
        chart: OfficeChart,
        layout: [ChartSeriesColumns],
        into grid: inout WorksheetGridAccumulator
    ) {
        for (sIdx, series) in chart.series.enumerated() {
            let cols = layout[sIdx]
            let xHeader = series.name.isEmpty ? "X\(sIdx + 1)" : "\(series.name) X"
            grid.setCell(row: 1, col: cols.xColumn, grid.intern(xHeader))
            grid.setCell(row: 1, col: cols.yColumn, grid.intern(series.name))
            if let bCol = cols.bubbleColumn {
                grid.setCell(row: 1, col: bCol, grid.intern("\(series.name) Size"))
            }
            for (rOffset, yVal) in series.values.enumerated() {
                let rowNum = rOffset + 2
                let xVal = (series.xValues != nil && rOffset < series.xValues!.count)
                    ? series.xValues![rOffset] : Double(rOffset + 1)
                grid.setCell(row: rowNum, col: cols.xColumn, .number(xVal))
                if !series.blankPoints.contains(rOffset) { grid.setCell(row: rowNum, col: cols.yColumn, .number(yVal)) }
                if let bCol = cols.bubbleColumn {
                    let bVal = (series.bubbleSizes != nil && rOffset < series.bubbleSizes!.count)
                        ? series.bubbleSizes![rOffset] : 1.0
                    grid.setCell(row: rowNum, col: bCol, .number(bVal))
                }
            }
        }
    }

    private static func populateSharedXYCells(
        chart: OfficeChart,
        layout: [ChartSeriesColumns],
        maxValRows: Int,
        into grid: inout WorksheetGridAccumulator
    ) {
        let hasExplicitX = chart.series.contains { $0.xValues?.isEmpty == false }
        if hasExplicitX || chart.categories.isEmpty {
            grid.setCell(row: 1, col: 0, grid.intern("X"))
            let firstX = chart.series.first?.xValues
            for rOffset in 0..<maxValRows {
                let xVal = (firstX != nil && rOffset < firstX!.count)
                    ? firstX![rOffset] : Double(rOffset + 1)
                grid.setCell(row: rOffset + 2, col: 0, .number(xVal))
            }
        } else {
            for (rOffset, cat) in chart.categories.enumerated() {
                grid.setCell(row: rOffset + 2, col: 0, grid.intern(cat))
            }
        }
        for (sIdx, series) in chart.series.enumerated() {
            let cols = layout[sIdx]
            grid.setCell(row: 1, col: cols.yColumn, grid.intern(series.name))
            for (rOffset, yVal) in series.values.enumerated() where !series.blankPoints.contains(rOffset) {
                grid.setCell(row: rOffset + 2, col: cols.yColumn, .number(yVal))
            }
            if let bCol = cols.bubbleColumn {
                grid.setCell(row: 1, col: bCol, grid.intern("\(series.name) Size"))
                for rOffset in 0..<series.values.count {
                    let bVal = (series.bubbleSizes != nil && rOffset < series.bubbleSizes!.count)
                        ? series.bubbleSizes![rOffset] : 1.0
                    grid.setCell(row: rOffset + 2, col: bCol, .number(bVal))
                }
            }
        }
    }

    private static func populateCategoryCells(
        chart: OfficeChart,
        layout: [ChartSeriesColumns],
        into grid: inout WorksheetGridAccumulator
    ) {
        for (rOffset, cat) in chart.categories.enumerated() {
            grid.setCell(row: rOffset + 2, col: 0, grid.intern(cat))
        }
        for (sIdx, series) in chart.series.enumerated() {
            let cols = layout[sIdx]
            grid.setCell(row: 1, col: cols.yColumn, grid.intern(series.name))
            for (rOffset, val) in series.values.enumerated() where !series.blankPoints.contains(rOffset) {
                grid.setCell(row: rOffset + 2, col: cols.yColumn, .number(val))
            }
        }
    }

    private static func buildWorksheetRootElement(
        grid: WorksheetGridAccumulator,
        maxColUsed: Int
    ) -> XMLElement {
        let sortedRowNums = grid.rowsByNumber.keys.sorted()
        let maxRowNum = sortedRowNums.last ?? 1
        let maxColLetter = DrawingMLChartWriter.excelColumnName(for: max(0, maxColUsed))
        let dimensionRef = "A1:\(maxColLetter)\(maxRowNum)"

        var rowElements: [XMLElement] = []
        rowElements.reserveCapacity(sortedRowNums.count)

        for rNum in sortedRowNums {
            guard let entries = grid.rowsByNumber[rNum] else { continue }
            let sortedEntries = entries.sorted { $0.0 < $1.0 }
            var cellEls: [XMLElement] = []
            cellEls.reserveCapacity(sortedEntries.count)
            for (colIdx, payload) in sortedEntries {
                let ref = "\(DrawingMLChartWriter.excelColumnName(for: colIdx))\(rNum)"
                switch payload {
                case .string(let sIdx):
                    let str = (sIdx >= 0 && sIdx < grid.sharedStrings.count) ? grid.sharedStrings[sIdx] : ""
                    cellEls.append(XMLElement("c", [("r", ref), ("t", "inlineStr")], elements: [
                        XMLElement("is", elements: [XMLElement("t", [("xml:space", "preserve")], text: str)])
                    ]))
                case .number(let num):
                    cellEls.append(XMLElement("c", [("r", ref)], elements: [
                        XMLElement("v", text: formatNumber(num))
                    ]))
                }
            }
            rowElements.append(XMLElement("row", [("r", String(rNum))], elements: cellEls))
        }

        return XMLElement(
            "worksheet",
            [("xmlns", spreadsheetNS)],
            elements: [
                XMLElement("dimension", [("ref", dimensionRef)]),
                XMLElement("sheetViews", elements: [XMLElement("sheetView", [("workbookViewId", "0")])]),
                XMLElement("sheetFormatPr", [("defaultRowHeight", "15")]),
                XMLElement("sheetData", elements: rowElements)
            ]
        )
    }

    // MARK: - ECMA-376 Chart Workbook Reader Lookup

    struct CellCoord: Hashable, Sendable {
        let row: Int
        let col: Int
    }

    package static func makeLookup(
        workbookData: Data,
        limits: SecurityLimits = .standard
    ) -> (@Sendable (String) -> [String])? {
        guard let package = try? OPCPackage(data: workbookData, limits: limits) else {
            return nil
        }

        let sharedStrings = parseSharedStrings(from: package, limits: limits)
        let sheetPaths = resolveWorksheetPaths(from: package, limits: limits)

        var sheetCellsByLowerName: [String: [CellCoord: String]] = [:]
        var fallbackSheetKey: String?

        for (name, path) in sheetPaths {
            guard let wsDoc = try? package.xmlPart(path, limits: limits),
                  let sheetData = wsDoc.root.firstChild(localName: "sheetData") else {
                continue
            }
            let cells = parseWorksheetCells(sheetData: sheetData, sharedStrings: sharedStrings)
            let key = name.lowercased()
            if fallbackSheetKey == nil { fallbackSheetKey = key }
            sheetCellsByLowerName[key] = cells
        }

        guard let firstKey = fallbackSheetKey else { return nil }
        let immutableSheets = sheetCellsByLowerName

        return { formula in
            evaluateFormulaLookup(formula, sheets: immutableSheets, defaultKey: firstKey)
        }
    }

    static func parseSharedStrings(
        from package: OPCPackage,
        limits: SecurityLimits
    ) -> [String] {
        guard let sstDoc = try? package.xmlPart("/xl/sharedStrings.xml", limits: limits) else {
            return []
        }
        var sharedStrings: [String] = []
        for si in sstDoc.root.children(localName: "si") {
            if let directT = si.firstChild(localName: "t") {
                sharedStrings.append(directT.textContent)
            } else {
                let runs = si.children(localName: "r").compactMap {
                    $0.firstChild(localName: "t")?.textContent
                }
                sharedStrings.append(runs.joined())
            }
        }
        return sharedStrings
    }

    private static func resolveWorksheetPaths(
        from package: OPCPackage,
        limits: SecurityLimits
    ) -> [(name: String, path: String)] {
        let wbPath: String
        if let mainRel = package.relationships(for: "/").first(where: {
            !$0.isExternal && $0.type.hasSuffix("/officeDocument")
        }) {
            wbPath = OPCPackage.resolveTarget(mainRel.target, relativeTo: "/")
        } else {
            wbPath = "/xl/workbook.xml"
        }

        let wbRels = Dictionary(
            package.relationships(for: wbPath).map { ($0.id, $0) },
            uniquingKeysWith: { a, _ in a }
        )
        var sheetPaths: [(name: String, path: String)] = []
        if let wbDoc = try? package.xmlPart(wbPath, limits: limits),
           let sheetsEl = wbDoc.root.firstChild(localName: "sheets") {
            for sheetEl in sheetsEl.children(localName: "sheet") {
                let name = sheetEl.attribute(localName: "name") ?? "Sheet1"
                let rId = sheetEl[attribute: "r:id"]
                    ?? sheetEl.attributes.first(where: { $0.prefix != nil && $0.localName == "id" })?.value
                if let rId, let rel = wbRels[rId], !rel.isExternal {
                    sheetPaths.append((name, OPCPackage.resolveTarget(rel.target, relativeTo: wbPath)))
                }
            }
        }
        if sheetPaths.isEmpty {
            sheetPaths.append(("Sheet1", "/xl/worksheets/sheet1.xml"))
        }
        return sheetPaths
    }

    private static func parseWorksheetCells(
        sheetData: XMLElement,
        sharedStrings: [String]
    ) -> [CellCoord: String] {
        var cells: [CellCoord: String] = [:]
        for rowEl in sheetData.children(localName: "row") {
            let rowFallback = rowEl.attribute(localName: "r").flatMap(Int.init) ?? 1
            for (cIdx, cEl) in rowEl.children(localName: "c").enumerated() {
                let coord: CellCoord
                if let ref = cEl.attribute(localName: "r"), let parsed = parseCellRef(ref) {
                    coord = parsed
                } else {
                    coord = CellCoord(row: rowFallback, col: cIdx + 1)
                }
                cells[coord] = extractCellTextValue(cEl: cEl, sharedStrings: sharedStrings)
            }
        }
        return cells
    }

    private static func extractCellTextValue(
        cEl: XMLElement,
        sharedStrings: [String]
    ) -> String {
        let cellType = cEl.attribute(localName: "t") ?? "n"
        switch cellType {
        case "s":
            if let idxStr = cEl.firstChild(localName: "v")?.textContent
                .trimmingCharacters(in: .whitespacesAndNewlines),
               let idx = Int(idxStr), idx >= 0, idx < sharedStrings.count {
                return sharedStrings[idx]
            }
            return ""
        case "inlineStr":
            guard let isEl = cEl.firstChild(localName: "is") else { return "" }
            if let tEl = isEl.firstChild(localName: "t") {
                return tEl.textContent
            }
            return isEl.children(localName: "r")
                .compactMap { $0.firstChild(localName: "t")?.textContent }
                .joined()
        case "b":
            let raw = cEl.firstChild(localName: "v")?.textContent
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? "0"
            return (raw == "1" || raw.caseInsensitiveCompare("true") == .orderedSame) ? "TRUE" : "FALSE"
        default:
            return cEl.firstChild(localName: "v")?.textContent
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        }
    }

    private static func evaluateFormulaLookup(
        _ formula: String,
        sheets: [String: [CellCoord: String]],
        defaultKey: String
    ) -> [String] {
        let trimmed = formula.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "()"))
        var results: [String] = []
        for segment in splitTopLevelCommas(trimmed) {
            let parts = segment.split(separator: "!", maxSplits: 1)
            guard parts.count == 2 else { continue }
            let rawSheet = parts[0].trimmingCharacters(in: .whitespaces)
            let unquotedSheet = unwrapSingleQuotes(rawSheet).lowercased()
            let grid = sheets[unquotedSheet] ?? sheets[defaultKey] ?? [:]
            let refPart = parts[1].replacingOccurrences(of: "$", with: "")
                .trimmingCharacters(in: .whitespaces)
            if let colonIdx = refPart.firstIndex(of: ":") {
                let startStr = String(refPart[..<colonIdx])
                let endStr = String(refPart[refPart.index(after: colonIdx)...])
                guard let start = parseCellRef(startStr), let end = parseCellRef(endStr) else { continue }
                let (r0, r1) = (min(start.row, end.row), max(start.row, end.row))
                let (c0, c1) = (min(start.col, end.col), max(start.col, end.col))
                guard (r1 - r0 + 1) * (c1 - c0 + 1) <= 100_000 else { continue }
                for r in r0...r1 {
                    for c in c0...c1 {
                        results.append(grid[CellCoord(row: r, col: c)] ?? "")
                    }
                }
            } else if let single = parseCellRef(refPart) {
                results.append(grid[single] ?? "")
            }
        }
        return results
    }

    // MARK: - Private Helpers

    private static func unwrapSingleQuotes(_ s: String) -> String {
        guard s.count >= 2, s.first == "'", s.last == "'" else { return s }
        let inner = String(s.dropFirst().dropLast())
        return inner.replacingOccurrences(of: "''", with: "'")
    }

    private static func splitTopLevelCommas(_ s: String) -> [String] {
        var parts: [String] = []
        var cur = ""
        var inQuotes = false
        for ch in s {
            if ch == "'" {
                inQuotes = !inQuotes
                cur.append(ch)
            } else if ch == "," && !inQuotes {
                parts.append(cur)
                cur = ""
            } else {
                cur.append(ch)
            }
        }
        if !cur.isEmpty { parts.append(cur) }
        return parts
    }

    static func parseCellRef(_ ref: String) -> CellCoord? {
        var col = 0
        var row = 0
        var sawCol = false
        var sawRow = false
        for scalar in ref.unicodeScalars {
            let v = scalar.value
            if (v >= 65 && v <= 90) || (v >= 97 && v <= 122) {
                guard !sawRow else { return nil }
                let upper = (v >= 97) ? (v - 32) : v
                col = col * 26 + Int(upper - 64)
                sawCol = true
                if col > maxExcelColumn { return nil }
            } else if v >= 48 && v <= 57 {
                guard sawCol else { return nil }
                row = row * 10 + Int(v - 48)
                sawRow = true
                if row > maxExcelRow { return nil }
            } else {
                return nil
            }
        }
        guard sawCol, sawRow, col >= 1, row >= 1 else { return nil }
        return CellCoord(row: row, col: col)
    }

    private static func formatNumber(_ value: Double) -> String {
        guard value.isFinite else { return "0" }
        if value == value.rounded(.towardZero), abs(value) < 1e15 {
            return String(Int64(value))
        }
        return String(value)
    }

    private static func buildMinimalStylesElement() -> XMLElement {
        XMLElement(
            "styleSheet",
            [("xmlns", spreadsheetNS)],
            elements: [
                XMLElement("fonts", [("count", "1")], elements: [
                    XMLElement("font", elements: [
                        XMLElement("sz", [("val", "11")]),
                        XMLElement("name", [("val", "Calibri")])
                    ])
                ]),
                XMLElement("fills", [("count", "2")], elements: [
                    XMLElement("fill", elements: [XMLElement("patternFill", [("patternType", "none")])]),
                    XMLElement("fill", elements: [XMLElement("patternFill", [("patternType", "gray125")])])
                ]),
                XMLElement("borders", [("count", "1")], elements: [
                    XMLElement("border", elements: [
                        XMLElement("left"), XMLElement("right"), XMLElement("top"), XMLElement("bottom"), XMLElement("diagonal")
                    ])
                ]),
                XMLElement("cellStyleXfs", [("count", "1")], elements: [
                    XMLElement("xf", [("numFmtId", "0"), ("fontId", "0"), ("fillId", "0"), ("borderId", "0")])
                ]),
                XMLElement("cellXfs", [("count", "1")], elements: [
                    XMLElement("xf", [("numFmtId", "0"), ("fontId", "0"), ("fillId", "0"), ("borderId", "0"), ("xfId", "0")])
                ]),
                XMLElement("cellStyles", [("count", "1")], elements: [
                    XMLElement("cellStyle", [("name", "Normal"), ("xfId", "0"), ("builtinId", "0")])
                ])
            ]
        )
    }
}
