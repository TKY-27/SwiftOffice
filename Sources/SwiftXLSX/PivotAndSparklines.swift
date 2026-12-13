import Foundation
import SwiftOfficeCore
import SwiftOfficeRender

private typealias XMLElement = SwiftOfficeCore.XMLElement
private typealias XMLDocument = SwiftOfficeCore.XMLDocument
private typealias XMLChild = SwiftOfficeCore.XMLChild

// MARK: - First-Class PivotTable Model

/// First-class declarative PivotTable specification supporting live grid aggregation
/// and ECMA-376 3-part (`pivotTableDefinition`, `pivotCacheDefinition`, `pivotCacheRecords`) persistence.
public struct PivotTable: Sendable, Hashable, Codable {
    /// ECMA-376 `ST_DataConsolidateFunction` aggregation functions.
    public enum Aggregation: String, Sendable, Hashable, Codable, CaseIterable {
        case sum
        case count
        case countNums
        case average
        case max
        case min
        case product
        case stdDev
        case stdDevP
        case variance
        case varianceP

        /// Exact ECMA-376 `ST_DataConsolidateFunction` XML attribute token.
        public var ooxmlFunctionName: String {
            switch self {
            case .sum:
                return "sum"
            case .count:
                return "count"
            case .countNums:
                return "countNums"
            case .average:
                return "average"
            case .max:
                return "max"
            case .min:
                return "min"
            case .product:
                return "product"
            case .stdDev:
                return "stdDev"
            case .stdDevP:
                return "stdDevp"
            case .variance:
                return "var"
            case .varianceP:
                return "varp"
            }
        }

        /// Parses an ECMA-376 `ST_DataConsolidateFunction` XML attribute token.
        public init?(ooxmlFunctionName: String) {
            switch ooxmlFunctionName {
            case "sum":
                self = .sum
            case "count":
                self = .count
            case "countNums":
                self = .countNums
            case "average":
                self = .average
            case "max":
                self = .max
            case "min":
                self = .min
            case "product":
                self = .product
            case "stdDev":
                self = .stdDev
            case "stdDevp", "stdDevP":
                self = .stdDevP
            case "var", "variance":
                self = .variance
            case "varp", "varianceP":
                self = .varianceP
            default:
                return nil
            }
        }

        /// Default Excel display header prefix for a value field.
        public var defaultHeaderPrefix: String {
            switch self {
            case .sum:
                return "Sum of "
            case .count:
                return "Count of "
            case .countNums:
                return "Count Numbers of "
            case .average:
                return "Average of "
            case .max:
                return "Max of "
            case .min:
                return "Min of "
            case .product:
                return "Product of "
            case .stdDev:
                return "StdDev of "
            case .stdDevP:
                return "StdDevp of "
            case .variance:
                return "Var of "
            case .varianceP:
                return "Varp of "
            }
        }
    }

    /// Data value field configuration inside a ``PivotTable``.
    public struct ValueField: Sendable, Hashable, Codable {
        public var sourceColumn: String
        public var displayName: String?
        public var aggregation: Aggregation
        public var numberFormat: String?

        public var resolvedDisplayName: String {
            if let custom = displayName, !custom.isEmpty {
                return custom
            }
            return "\(aggregation.defaultHeaderPrefix)\(sourceColumn)"
        }

        public init(
            sourceColumn: String,
            displayName: String? = nil,
            aggregation: Aggregation = .sum,
            numberFormat: String? = nil
        ) {
            self.sourceColumn = sourceColumn
            self.displayName = displayName
            self.aggregation = aggregation
            self.numberFormat = numberFormat
        }
    }

    /// Report filter (page axis) field configuration inside a ``PivotTable``.
    public struct FilterField: Sendable, Hashable, Codable {
        public var sourceColumn: String
        public var selectedValues: Set<String>?

        public init(sourceColumn: String, selectedValues: Set<String>? = nil) {
            self.sourceColumn = sourceColumn
            self.selectedValues = selectedValues
        }
    }

    private enum CodingKeys: String, CodingKey {
        case name
        case sourceSheetName
        case sourceRange
        case targetSheetName
        case targetOrigin
        case rowFields
        case columnFields
        case valueFields
        case filterFields
        case showRowGrandTotals
        case showColumnGrandTotals
        case styleName
    }

    public var name: String
    public var sourceSheetName: String
    public var sourceRange: CellRange
    public var targetSheetName: String
    public var targetOrigin: CellAddress
    public var rowFields: [String]
    public var columnFields: [String]
    public var valueFields: [ValueField]
    public var filterFields: [FilterField]
    public var showRowGrandTotals: Bool
    public var showColumnGrandTotals: Bool
    public var styleName: String

    public init(
        name: String,
        sourceSheetName: String,
        sourceRange: CellRange,
        targetSheetName: String,
        targetOrigin: CellAddress,
        rowFields: [String] = [],
        columnFields: [String] = [],
        valueFields: [ValueField] = [],
        filterFields: [FilterField] = [],
        showRowGrandTotals: Bool = true,
        showColumnGrandTotals: Bool = true,
        styleName: String = "PivotStyleLight16"
    ) {
        self.name = name
        self.sourceSheetName = sourceSheetName
        self.sourceRange = sourceRange
        self.targetSheetName = targetSheetName
        self.targetOrigin = targetOrigin
        self.rowFields = rowFields
        self.columnFields = columnFields
        self.valueFields = valueFields
        self.filterFields = filterFields
        self.showRowGrandTotals = showRowGrandTotals
        self.showColumnGrandTotals = showColumnGrandTotals
        self.styleName = styleName
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.name = try container.decode(String.self, forKey: .name)
        self.sourceSheetName = try container.decode(String.self, forKey: .sourceSheetName)
        let rangeString = try container.decode(String.self, forKey: .sourceRange)
        self.sourceRange = try CellRange(rangeString)
        self.targetSheetName = try container.decode(String.self, forKey: .targetSheetName)
        let originString = try container.decode(String.self, forKey: .targetOrigin)
        self.targetOrigin = try CellAddress(originString)
        self.rowFields = try container.decode([String].self, forKey: .rowFields)
        self.columnFields = try container.decode([String].self, forKey: .columnFields)
        self.valueFields = try container.decode([ValueField].self, forKey: .valueFields)
        self.filterFields = try container.decode([FilterField].self, forKey: .filterFields)
        self.showRowGrandTotals = try container.decode(Bool.self, forKey: .showRowGrandTotals)
        self.showColumnGrandTotals = try container.decode(Bool.self, forKey: .showColumnGrandTotals)
        self.styleName = try container.decode(String.self, forKey: .styleName)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(name, forKey: .name)
        try container.encode(sourceSheetName, forKey: .sourceSheetName)
        try container.encode(sourceRange.description, forKey: .sourceRange)
        try container.encode(targetSheetName, forKey: .targetSheetName)
        try container.encode(targetOrigin.description, forKey: .targetOrigin)
        try container.encode(rowFields, forKey: .rowFields)
        try container.encode(columnFields, forKey: .columnFields)
        try container.encode(valueFields, forKey: .valueFields)
        try container.encode(filterFields, forKey: .filterFields)
        try container.encode(showRowGrandTotals, forKey: .showRowGrandTotals)
        try container.encode(showColumnGrandTotals, forKey: .showColumnGrandTotals)
        try container.encode(styleName, forKey: .styleName)
    }
}

// MARK: - Internal Pivot Grouping & Evaluation Structures

private enum PivotBucketKey: Sendable, Hashable, Comparable {
    case number(Double)
    case date(Double)
    case text(String)
    case boolean(Bool)
    case error(String)
    case blank

    static func from(_ value: CellValue, uses1904: Bool) -> PivotBucketKey {
        switch value {
        case .number(let num):
            return num.isFinite ? .number(num == 0 ? 0 : num) : .error("#NUM!")
        case .date(let date):
            return .date(SpreadsheetFormat.serial(date, epoch1904: uses1904))
        case .text(let str):
            return .text(str)
        case .boolean(let flag):
            return .boolean(flag)
        case .error(let code):
            return .error(code)
        case .blank:
            return .blank
        }
    }

    var filterToken: String {
        switch self {
        case .number(let num):
            if num.rounded(.towardZero) == num, abs(num) < 9_007_199_254_740_992.0 {
                return String(Int64(num))
            }
            return String(num)
        case .date(let serial):
            let cell = Cell(.date(pivotSerialToUTCDate(serial)))
            return SpreadsheetFormat.format(cell, epoch1904: false).text
        case .text(let str):
            return str
        case .boolean(let flag):
            return flag ? "TRUE" : "FALSE"
        case .error(let code):
            return code
        case .blank:
            return ""
        }
    }

    func toCellValue(uses1904: Bool) -> CellValue {
        switch self {
        case .number(let num):
            return .number(num)
        case .date(let serial):
            return .date(pivotSerialToUTCDate(serial, uses1904: uses1904))
        case .text(let str):
            return .text(str)
        case .boolean(let flag):
            return .boolean(flag)
        case .error(let code):
            return .error(code)
        case .blank:
            return .text("(blank)")
        }
    }

    private var sortRank: Int {
        switch self {
        case .number:
            return 0
        case .date:
            return 1
        case .text:
            return 2
        case .boolean:
            return 3
        case .error:
            return 4
        case .blank:
            return 5
        }
    }

    static func < (lhs: PivotBucketKey, rhs: PivotBucketKey) -> Bool {
        if lhs.sortRank != rhs.sortRank {
            return lhs.sortRank < rhs.sortRank
        }
        switch (lhs, rhs) {
        case (.number(let leftNum), .number(let rightNum)):
            return leftNum < rightNum
        case (.date(let leftSer), .date(let rightSer)):
            return leftSer < rightSer
        case (.text(let leftStr), .text(let rightStr)):
            return leftStr.localizedStandardCompare(rightStr) == .orderedAscending
        case (.boolean(let leftFlag), .boolean(let rightFlag)):
            return !leftFlag && rightFlag
        case (.error(let leftErr), .error(let rightErr)):
            return leftErr < rightErr
        default:
            return false
        }
    }
}

private func pivotSerialToUTCDate(_ serial: Double, uses1904: Bool = false) -> Date {
    let wholeDays = Int(floor(serial))
    let fraction = serial - floor(serial)
    let daysSince1970: Int
    if uses1904 {
        daysSince1970 = wholeDays - 24_107
    } else if wholeDays >= 61 {
        daysSince1970 = wholeDays - 25_569
    } else if wholeDays == 60 {
        daysSince1970 = -25_509
    } else {
        daysSince1970 = wholeDays - 25_568
    }
    return Date(timeIntervalSince1970: Double(daysSince1970) * 86_400.0 + (fraction * 86_400_000.0).rounded() / 1_000.0)
}

private struct PivotTuple: Sendable, Hashable, Comparable {
    let items: [PivotBucketKey]

    static func < (lhs: PivotTuple, rhs: PivotTuple) -> Bool {
        let count = min(lhs.items.count, rhs.items.count)
        for idx in 0..<count where lhs.items[idx] != rhs.items[idx] {
            return lhs.items[idx] < rhs.items[idx]
        }
        return lhs.items.count < rhs.items.count
    }
}

// MARK: - PivotTableEngine Live Aggregator & ECMA-376 3-Part Codec

private struct PivotSnapshot: Sendable {
    let headers: [String]
    let headerLookup: [String: Int]
    let allRecords: [[PivotBucketKey]]
    let filteredRecords: [[PivotBucketKey]]
    let sharedItemsByField: [[PivotBucketKey]]
    let sharedIndexMaps: [[PivotBucketKey: Int]]
    let rowFieldIndices: [Int]
    let colFieldIndices: [Int]
    let filterFieldIndices: [Int]
    let valueFieldIndices: [Int]
    let rowTuples: [PivotTuple]
    let colTuples: [PivotTuple]
}

private struct PivotMaterializedGrid: Sendable {
    let range: CellRange
    let firstHeaderRowOffset: Int
    let firstDataRowOffset: Int
    let firstDataColOffset: Int
}

/// Live PivotTable evaluator and ECMA-376 3-part (`pivotCacheDefinition`, `pivotCacheRecords`,
/// `pivotTableDefinition`) OPC serializer and parser.
public enum PivotTableEngine {
    static let pivotCacheDefContentType =
        "application/vnd.openxmlformats-officedocument.spreadsheetml.pivotCacheDefinition+xml"
    static let pivotCacheRecordsContentType =
        "application/vnd.openxmlformats-officedocument.spreadsheetml.pivotCacheRecords+xml"
    static let pivotTableContentType =
        "application/vnd.openxmlformats-officedocument.spreadsheetml.pivotTable+xml"

    static let pivotCacheDefRelType =
        "http://schemas.openxmlformats.org/officeDocument/2006/relationships/pivotCacheDefinition"
    static let pivotCacheRecordsRelType =
        "http://schemas.openxmlformats.org/officeDocument/2006/relationships/pivotCacheRecords"
    static let pivotTableRelType =
        "http://schemas.openxmlformats.org/officeDocument/2006/relationships/pivotTable"

    /// Evaluates `pivot` against `workbook` and writes the live aggregated summary grid
    /// onto `pivot.targetSheetName` at `pivot.targetOrigin`.
    public static func refresh(_ pivot: PivotTable, in workbook: inout Workbook) throws {
        guard !pivot.valueFields.isEmpty else {
            throw OfficeError.malformedXML(part: "pivotTable", reason: "PivotTable '\(pivot.name)' must define at least one ValueField")
        }
        let snapshot = try buildSnapshot(for: pivot, in: workbook)
        let targetIndex = ensureWorksheetIndex(named: pivot.targetSheetName, in: &workbook)
        _ = try writeSummaryGrid(
            for: pivot,
            snapshot: snapshot,
            uses1904: workbook.uses1904DateSystem,
            into: &workbook.sheets[targetIndex]
        )
    }

    /// Serializes ECMA-376 PivotCache and PivotTable XML parts and relationships into `package`.
    public static func serializeParts(
        for pivots: [PivotTable],
        workbook: Workbook,
        into package: inout OPCPackage
    ) throws(OfficeError) {
        guard !pivots.isEmpty else {
            return
        }
        try PivotXMLPackageWriter.serialize(pivots: pivots, workbook: workbook, into: &package)
    }

    /// Reads all ECMA-376 PivotTable definitions and linked PivotCaches from `package`.
    public static func readPivots(
        from package: OPCPackage,
        sheets: [Worksheet],
        limits: SecurityLimits = .standard
    ) throws(OfficeError) -> [PivotTable] {
        try PivotXMLPackageReader.readAll(from: package, sheets: sheets, limits: limits)
    }
}

// MARK: - Pivot Snapshot Extraction & Statistical Aggregation

extension PivotTableEngine {
    fileprivate static func buildSnapshot(
        for pivot: PivotTable,
        in workbook: Workbook
    ) throws(OfficeError) -> PivotSnapshot {
        guard let sourceSheet = workbook.sheets.first(where: { $0.name == pivot.sourceSheetName }) else {
            throw OfficeError.missingRequiredPart("PivotTable source worksheet '\(pivot.sourceSheetName)' not found")
        }
        let minRow = min(pivot.sourceRange.start.row, pivot.sourceRange.end.row)
        let maxRow = max(pivot.sourceRange.start.row, pivot.sourceRange.end.row)
        let minCol = min(pivot.sourceRange.start.column, pivot.sourceRange.end.column)
        let maxCol = max(pivot.sourceRange.start.column, pivot.sourceRange.end.column)

        let headers = try extractHeaderNames(from: sourceSheet, row: minRow, minCol: minCol, maxCol: maxCol)
        var headerLookup: [String: Int] = [:]
        for (offset, title) in headers.enumerated() where headerLookup[title] == nil {
            headerLookup[title] = offset
        }

        let rowIndices = try resolveFieldIndices(pivot.rowFields, lookup: headerLookup, pivotName: pivot.name)
        let colIndices = try resolveFieldIndices(pivot.columnFields, lookup: headerLookup, pivotName: pivot.name)
        let filterIndices = try resolveFieldIndices(
            pivot.filterFields.map(\.sourceColumn),
            lookup: headerLookup,
            pivotName: pivot.name
        )
        let valueIndices = try resolveFieldIndices(
            pivot.valueFields.map(\.sourceColumn),
            lookup: headerLookup,
            pivotName: pivot.name
        )

        let allRecords = try extractSourceRecords(
            from: sourceSheet,
            dataRows: (minRow + 1)...max(minRow, maxRow),
            hasDataRows: maxRow > minRow,
            columns: minCol...maxCol,
            uses1904: workbook.uses1904DateSystem
        )
        let filteredRecords = filterRecords(allRecords, filters: pivot.filterFields, filterIndices: filterIndices)
        let shared = buildSharedItems(columnCount: headers.count, records: allRecords)

        let rowTuples = collectSortedTuples(from: filteredRecords, fieldIndices: rowIndices)
        let colTuples = collectSortedTuples(from: filteredRecords, fieldIndices: colIndices)

        return PivotSnapshot(
            headers: headers,
            headerLookup: headerLookup,
            allRecords: allRecords,
            filteredRecords: filteredRecords,
            sharedItemsByField: shared.items,
            sharedIndexMaps: shared.maps,
            rowFieldIndices: rowIndices,
            colFieldIndices: colIndices,
            filterFieldIndices: filterIndices,
            valueFieldIndices: valueIndices,
            rowTuples: rowTuples,
            colTuples: colTuples
        )
    }

    private static func extractHeaderNames(
        from sheet: Worksheet,
        row: Int,
        minCol: Int,
        maxCol: Int
    ) throws(OfficeError) -> [String] {
        var names: [String] = []
        names.reserveCapacity(maxCol - minCol + 1)
        for col in minCol...maxCol {
            let addr = try makeCellAddress(row: row, column: col)
            let rawName: String
            if let cell = sheet.cells[addr] {
                switch cell.value {
                case .text(let str):
                    rawName = str.trimmingCharacters(in: .whitespacesAndNewlines)
                case .blank:
                    rawName = ""
                default:
                    rawName = SpreadsheetFormat.format(cell, epoch1904: false).text
                }
            } else {
                rawName = ""
            }
            let fallback = "Column\(col - minCol + 1)"
            names.append(rawName.isEmpty ? fallback : rawName)
        }
        return names
    }

    private static func resolveFieldIndices(
        _ names: [String],
        lookup: [String: Int],
        pivotName: String
    ) throws(OfficeError) -> [Int] {
        var indices: [Int] = []
        indices.reserveCapacity(names.count)
        for fieldName in names {
            if let exact = lookup[fieldName] {
                indices.append(exact)
            } else if let matched = lookup.first(where: { $0.key.caseInsensitiveCompare(fieldName) == .orderedSame })?.value {
                indices.append(matched)
            } else {
                throw OfficeError.malformedXML(part: "pivotTable", reason: "Column '\(fieldName)' not found in source range for PivotTable '\(pivotName)'")
            }
        }
        return indices
    }

    private static func extractSourceRecords(
        from sheet: Worksheet,
        dataRows: ClosedRange<Int>,
        hasDataRows: Bool,
        columns: ClosedRange<Int>,
        uses1904: Bool
    ) throws(OfficeError) -> [[PivotBucketKey]] {
        guard hasDataRows else {
            return []
        }
        var records: [[PivotBucketKey]] = []
        let width = columns.count
        for row in dataRows {
            var rowBuckets: [PivotBucketKey] = []
            rowBuckets.reserveCapacity(width)
            var hasNonBlank = false
            for col in columns {
                let addr = try makeCellAddress(row: row, column: col)
                let cellVal = sheet.cells[addr]?.value ?? .blank
                if cellVal != .blank {
                    hasNonBlank = true
                }
                rowBuckets.append(PivotBucketKey.from(cellVal, uses1904: uses1904))
            }
            if hasNonBlank {
                records.append(rowBuckets)
            }
        }
        return records
    }

    private static func filterRecords(
        _ records: [[PivotBucketKey]],
        filters: [PivotTable.FilterField],
        filterIndices: [Int]
    ) -> [[PivotBucketKey]] {
        guard !filters.isEmpty else {
            return records
        }
        return records.filter { record in
            for (idx, filterField) in filters.enumerated() {
                guard let allowed = filterField.selectedValues else {
                    continue
                }
                let colOffset = filterIndices[idx]
                let token = record[colOffset].filterToken
                if !allowed.contains(token) {
                    return false
                }
            }
            return true
        }
    }

    private static func buildSharedItems(
        columnCount: Int,
        records: [[PivotBucketKey]]
    ) -> (items: [[PivotBucketKey]], maps: [[PivotBucketKey: Int]]) {
        var allItems: [[PivotBucketKey]] = []
        var allMaps: [[PivotBucketKey: Int]] = []
        allItems.reserveCapacity(columnCount)
        allMaps.reserveCapacity(columnCount)

        for colIdx in 0..<columnCount {
            var distinctSet: Set<PivotBucketKey> = []
            for record in records {
                distinctSet.insert(record[colIdx])
            }
            let sorted = distinctSet.sorted()
            var indexMap: [PivotBucketKey: Int] = [:]
            for (pos, item) in sorted.enumerated() {
                indexMap[item] = pos
            }
            allItems.append(sorted)
            allMaps.append(indexMap)
        }
        return (allItems, allMaps)
    }

    private static func collectSortedTuples(
        from records: [[PivotBucketKey]],
        fieldIndices: [Int]
    ) -> [PivotTuple] {
        guard !fieldIndices.isEmpty else {
            return [PivotTuple(items: [])]
        }
        var distinct: Set<PivotTuple> = []
        for record in records {
            let items = fieldIndices.map { record[$0] }
            distinct.insert(PivotTuple(items: items))
        }
        return distinct.sorted()
    }

    fileprivate static func ensureWorksheetIndex(named name: String, in workbook: inout Workbook) -> Int {
        if let existing = workbook.sheets.firstIndex(where: { $0.name == name }) {
            return existing
        }
        workbook.sheets.append(Worksheet(name: name))
        return workbook.sheets.count - 1
    }

    fileprivate static func makeCellAddress(row: Int, column: Int) throws(OfficeError) -> CellAddress {
        do {
            return try CellAddress(row: row, column: column)
        } catch {
            throw OfficeError.malformedXML(part: "pivotTable", reason: "Invalid cell coordinates (\(row), \(column))")
        }
    }

    fileprivate static func makeCellRange(start: CellAddress, end: CellAddress) throws(OfficeError) -> CellRange {
        do {
            return try CellRange("\(start.description):\(end.description)")
        } catch {
            throw OfficeError.malformedXML(part: "pivotTable", reason: "Invalid cell range \(start.description):\(end.description)")
        }
    }
}

// MARK: - Pivot Summary Grid Materializer & Aggregator Math

extension PivotTableEngine {
    fileprivate static func writeSummaryGrid(
        for pivot: PivotTable,
        snapshot: PivotSnapshot,
        uses1904: Bool,
        into sheet: inout Worksheet
    ) throws(OfficeError) -> PivotMaterializedGrid {
        let originRow = pivot.targetOrigin.row
        let originCol = pivot.targetOrigin.column
        let labelColCount = max(pivot.rowFields.count, pivot.rowFields.isEmpty ? 0 : 1)
        let headerRowCount = max(pivot.columnFields.count, 1) + (pivot.columnFields.isEmpty || pivot.valueFields.count <= 1 ? 0 : 1)
        let valueCount = max(pivot.valueFields.count, 1)
        let includeRowGrand = pivot.showRowGrandTotals && !pivot.columnFields.isEmpty
        let includeColGrand = pivot.showColumnGrandTotals && !pivot.rowFields.isEmpty

        try writeGridHeaders(
            pivot: pivot,
            snapshot: snapshot,
            uses1904: uses1904,
            layout: (originRow, originCol, labelColCount, headerRowCount, includeRowGrand),
            into: &sheet
        )

        var matrixBuckets: [PivotTuple: [PivotTuple: [[PivotBucketKey]]]] = [:]
        var rowTotalsBuckets: [PivotTuple: [[PivotBucketKey]]] = [:]
        var colTotalsBuckets: [PivotTuple: [[PivotBucketKey]]] = [:]

        for record in snapshot.filteredRecords {
            let rTuple = PivotTuple(items: snapshot.rowFieldIndices.map { record[$0] })
            let cTuple = PivotTuple(items: snapshot.colFieldIndices.map { record[$0] })
            matrixBuckets[rTuple, default: [:]][cTuple, default: []].append(record)
            rowTotalsBuckets[rTuple, default: []].append(record)
            colTotalsBuckets[cTuple, default: []].append(record)
        }

        var currentRow = originRow + headerRowCount
        for rTuple in snapshot.rowTuples {
            for (fieldOffset, item) in rTuple.items.enumerated() {
                let addr = try makeCellAddress(row: currentRow, column: originCol + fieldOffset)
                sheet.cells[addr] = Cell(item.toCellValue(uses1904: uses1904))
            }
            var dataCol = originCol + labelColCount
            for cTuple in snapshot.colTuples {
                let cellRecords = matrixBuckets[rTuple]?[cTuple] ?? []
                try writeAggregatedValues(
                    records: cellRecords,
                    pivot: pivot,
                    valueFieldIndices: snapshot.valueFieldIndices,
                    origin: (currentRow, dataCol),
                    into: &sheet
                )
                dataCol += valueCount
            }
            if includeRowGrand {
                let rowRecords = rowTotalsBuckets[rTuple] ?? []
                try writeAggregatedValues(
                    records: rowRecords,
                    pivot: pivot,
                    valueFieldIndices: snapshot.valueFieldIndices,
                    origin: (currentRow, dataCol),
                    into: &sheet
                )
            }
            currentRow += 1
        }

        if includeColGrand {
            let grandLabelAddr = try makeCellAddress(row: currentRow, column: originCol)
            sheet.cells[grandLabelAddr] = Cell(.text("Grand Total"))
            for blankOffset in 1..<max(labelColCount, 1) {
                let blankAddr = try makeCellAddress(row: currentRow, column: originCol + blankOffset)
                sheet.cells[blankAddr] = Cell(.blank)
            }
            var dataCol = originCol + labelColCount
            for cTuple in snapshot.colTuples {
                let colRecords = colTotalsBuckets[cTuple] ?? []
                try writeAggregatedValues(
                    records: colRecords,
                    pivot: pivot,
                    valueFieldIndices: snapshot.valueFieldIndices,
                    origin: (currentRow, dataCol),
                    into: &sheet
                )
                dataCol += valueCount
            }
            if includeRowGrand {
                try writeAggregatedValues(
                    records: snapshot.filteredRecords,
                    pivot: pivot,
                    valueFieldIndices: snapshot.valueFieldIndices,
                    origin: (currentRow, dataCol),
                    into: &sheet
                )
            }
            currentRow += 1
        }

        let totalDataCols = snapshot.colTuples.count * valueCount + (includeRowGrand ? valueCount : 0)
        let lastRow = max(originRow, currentRow - 1)
        let lastCol = max(originCol, originCol + labelColCount + max(totalDataCols, 1) - 1)
        let endAddr = try makeCellAddress(row: lastRow, column: lastCol)
        let fullRange = try makeCellRange(start: pivot.targetOrigin, end: endAddr)
        return PivotMaterializedGrid(
            range: fullRange,
            firstHeaderRowOffset: 1,
            firstDataRowOffset: headerRowCount,
            firstDataColOffset: labelColCount
        )
    }

    private static func writeGridHeaders(
        pivot: PivotTable,
        snapshot: PivotSnapshot,
        uses1904: Bool,
        layout: (originRow: Int, originCol: Int, labelCols: Int, headerRows: Int, includeRowGrand: Bool),
        into sheet: inout Worksheet
    ) throws(OfficeError) {
        let headerBottomRow = layout.originRow + layout.headerRows - 1
        for (offset, rowFieldName) in pivot.rowFields.enumerated() {
            let addr = try makeCellAddress(row: headerBottomRow, column: layout.originCol + offset)
            sheet.cells[addr] = Cell(.text(rowFieldName))
        }

        let valueCount = max(pivot.valueFields.count, 1)
        var dataCol = layout.originCol + layout.labelCols

        if pivot.columnFields.isEmpty {
            for (valOffset, valField) in pivot.valueFields.enumerated() {
                let addr = try makeCellAddress(row: layout.originRow, column: dataCol + valOffset)
                sheet.cells[addr] = Cell(.text(valField.resolvedDisplayName))
            }
            return
        }

        for cTuple in snapshot.colTuples {
            for (level, bucket) in cTuple.items.enumerated() {
                let addr = try makeCellAddress(row: layout.originRow + level, column: dataCol)
                sheet.cells[addr] = Cell(bucket.toCellValue(uses1904: uses1904))
            }
            if pivot.valueFields.count > 1 {
                for (valOffset, valField) in pivot.valueFields.enumerated() {
                    let addr = try makeCellAddress(row: headerBottomRow, column: dataCol + valOffset)
                    sheet.cells[addr] = Cell(.text(valField.resolvedDisplayName))
                }
            }
            dataCol += valueCount
        }

        if layout.includeRowGrand {
            let grandAddr = try makeCellAddress(row: layout.originRow, column: dataCol)
            sheet.cells[grandAddr] = Cell(.text("Grand Total"))
            if pivot.valueFields.count > 1 {
                for (valOffset, valField) in pivot.valueFields.enumerated() {
                    let addr = try makeCellAddress(row: headerBottomRow, column: dataCol + valOffset)
                    sheet.cells[addr] = Cell(.text("Total \(valField.resolvedDisplayName)"))
                }
            }
        }
    }

    private static func writeAggregatedValues(
        records: [[PivotBucketKey]],
        pivot: PivotTable,
        valueFieldIndices: [Int],
        origin: (row: Int, col: Int),
        into sheet: inout Worksheet
    ) throws(OfficeError) {
        for (valOffset, valField) in pivot.valueFields.enumerated() {
            let fieldIdx = valueFieldIndices[valOffset]
            let computed = evaluateAggregation(valField.aggregation, records: records, fieldIndex: fieldIdx)
            let addr = try makeCellAddress(row: origin.row, column: origin.col + valOffset)
            sheet.cells[addr] = Cell(computed)
        }
    }

    fileprivate static func evaluateAggregation(
        _ aggregation: PivotTable.Aggregation,
        records: [[PivotBucketKey]],
        fieldIndex: Int
    ) -> CellValue {
        if records.isEmpty {
            return .blank
        }

        var nonBlankCount = 0
        var numbers: [Double] = []
        numbers.reserveCapacity(records.count)

        for record in records {
            let bucket = record[fieldIndex]
            if bucket != .blank {
                nonBlankCount += 1
            }
            switch bucket {
            case .number(let num):
                numbers.append(num)
            case .date(let serial):
                numbers.append(serial)
            default:
                break
            }
        }

        switch aggregation {
        case .sum:
            return numbers.isEmpty ? .number(0) : .number(numbers.reduce(0.0, +))
        case .count:
            return .number(Double(nonBlankCount))
        case .countNums:
            return .number(Double(numbers.count))
        case .average:
            guard !numbers.isEmpty else {
                return .error("#DIV/0!")
            }
            return .number(numbers.reduce(0.0, +) / Double(numbers.count))
        case .max:
            return .number(numbers.max() ?? 0.0)
        case .min:
            return .number(numbers.min() ?? 0.0)
        case .product:
            return numbers.isEmpty ? .number(0.0) : .number(numbers.reduce(1.0, *))
        case .stdDev:
            return computeDispersion(numbers, sample: true, squareRoot: true)
        case .stdDevP:
            return computeDispersion(numbers, sample: false, squareRoot: true)
        case .variance:
            return computeDispersion(numbers, sample: true, squareRoot: false)
        case .varianceP:
            return computeDispersion(numbers, sample: false, squareRoot: false)
        }
    }

    private static func computeDispersion(
        _ values: [Double],
        sample: Bool,
        squareRoot: Bool
    ) -> CellValue {
        let minRequired = sample ? 2 : 1
        guard values.count >= minRequired else {
            return .error("#DIV/0!")
        }
        let mean = values.reduce(0.0, +) / Double(values.count)
        var sumSq = 0.0
        for val in values {
            let diff = val - mean
            sumSq += diff * diff
        }
        let denominator = Double(sample ? values.count - 1 : values.count)
        let varianceVal = sumSq / denominator
        return .number(squareRoot ? varianceVal.squareRoot() : varianceVal)
    }

    fileprivate static func computeLayoutBounds(
        for pivot: PivotTable,
        snapshot: PivotSnapshot
    ) throws(OfficeError) -> PivotMaterializedGrid {
        let originRow = pivot.targetOrigin.row
        let originCol = pivot.targetOrigin.column
        let labelColCount = pivot.rowFields.count
        let headerRowCount = max(pivot.columnFields.count, 1) + (pivot.columnFields.isEmpty || pivot.valueFields.count <= 1 ? 0 : 1)
        let valueCount = max(pivot.valueFields.count, 1)
        let includeRowGrand = pivot.showRowGrandTotals && !pivot.columnFields.isEmpty
        let includeColGrand = pivot.showColumnGrandTotals && !pivot.rowFields.isEmpty
        let dataRows = snapshot.rowTuples.count + (includeColGrand ? 1 : 0)
        let totalDataCols = snapshot.colTuples.count * valueCount + (includeRowGrand ? valueCount : 0)
        let endRow = max(originRow, originRow + headerRowCount + dataRows - 1)
        let endCol = max(originCol, originCol + labelColCount + max(totalDataCols, 1) - 1)
        let endAddr = try makeCellAddress(row: endRow, column: endCol)
        let fullRange = try makeCellRange(start: pivot.targetOrigin, end: endAddr)
        return PivotMaterializedGrid(
            range: fullRange,
            firstHeaderRowOffset: 1,
            firstDataRowOffset: headerRowCount,
            firstDataColOffset: labelColCount
        )
    }
}

// MARK: - ECMA-376 3-Part PivotTable OPC Package Serializer

private enum PivotXMLPackageWriter {
    private static let workbookPartPath = "/xl/workbook.xml"
    private static let workbookMainContentType =
        "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"
    private static let customDataFieldExtURI = "{78C0D931-6437-407D-A8EE-F0AAD7539E65}"

    static func serialize(
        pivots: [PivotTable],
        workbook: Workbook,
        into package: inout OPCPackage
    ) throws(OfficeError) {
        let sheetPathsByName = try resolveWorksheetPaths(in: package, workbook: workbook)
        var registeredCaches: [(cacheId: Int, relId: String)] = []

        for (offset, pivot) in pivots.enumerated() {
            let partIndex = offset + 1
            let cacheId = partIndex
            let snapshot = try PivotTableEngine.buildSnapshot(for: pivot, in: workbook)
            let layout = try PivotTableEngine.computeLayoutBounds(for: pivot, snapshot: snapshot)

            let cacheDefPath = "/xl/pivotCache/pivotCacheDefinition\(partIndex).xml"
            let cacheRecPath = "/xl/pivotCache/pivotCacheRecords\(partIndex).xml"
            let pivotTablePath = "/xl/pivotTables/pivotTable\(partIndex).xml"

            let recordsDoc = try parseStandaloneXML(buildCacheRecordsXML(snapshot: snapshot))
            try package.setXMLPart(
                cacheRecPath,
                contentType: PivotTableEngine.pivotCacheRecordsContentType,
                document: recordsDoc
            )

            let recRelTarget = OPCPackage.relativeTarget(to: cacheRecPath, from: cacheDefPath)
            let recRelId = package.addRelationship(
                from: cacheDefPath,
                type: PivotTableEngine.pivotCacheRecordsRelType,
                target: recRelTarget,
                isExternal: false,
                preferredId: "rId1"
            )

            let cacheDefXML = buildCacheDefinitionXML(
                pivot: pivot,
                snapshot: snapshot,
                recordsRelId: recRelId,
                uses1904: workbook.uses1904DateSystem
            )
            let cacheDefDoc = try parseStandaloneXML(cacheDefXML)
            try package.setXMLPart(
                cacheDefPath,
                contentType: PivotTableEngine.pivotCacheDefContentType,
                document: cacheDefDoc
            )

            let wbCacheTarget = OPCPackage.relativeTarget(to: cacheDefPath, from: workbookPartPath)
            let wbCacheRelId = package.addRelationship(
                from: workbookPartPath,
                type: PivotTableEngine.pivotCacheDefRelType,
                target: wbCacheTarget,
                isExternal: false,
                preferredId: nil
            )
            registeredCaches.append((cacheId, wbCacheRelId))

            let pivotDefXML = buildPivotTableDefinitionXML(
                pivot: pivot,
                cacheId: cacheId,
                snapshot: snapshot,
                layout: layout
            )
            let pivotDefDoc = try parseStandaloneXML(pivotDefXML)
            try package.setXMLPart(
                pivotTablePath,
                contentType: PivotTableEngine.pivotTableContentType,
                document: pivotDefDoc
            )

            let ptToCacheTarget = OPCPackage.relativeTarget(to: cacheDefPath, from: pivotTablePath)
            _ = package.addRelationship(
                from: pivotTablePath,
                type: PivotTableEngine.pivotCacheDefRelType,
                target: ptToCacheTarget,
                isExternal: false,
                preferredId: "rId1"
            )

            guard let targetSheetPath = sheetPathsByName[pivot.targetSheetName] else {
                throw OfficeError.missingRequiredPart("Target worksheet '\(pivot.targetSheetName)' missing in package")
            }
            let sheetToPivotTarget = OPCPackage.relativeTarget(to: pivotTablePath, from: targetSheetPath)
            _ = package.addRelationship(
                from: targetSheetPath,
                type: PivotTableEngine.pivotTableRelType,
                target: sheetToPivotTarget,
                isExternal: false,
                preferredId: nil
            )
        }

        try injectWorkbookPivotCaches(registeredCaches, into: &package)
    }

    private static func resolveWorksheetPaths(
        in package: OPCPackage,
        workbook: Workbook
    ) throws(OfficeError) -> [String: String] {
        var mapping: [String: String] = [:]
        if let wbDoc = try package.xmlPart(workbookPartPath, limits: .standard) {
            var relLookup: [String: String] = [:]
            for rel in package.relationships(for: workbookPartPath) where !rel.isExternal {
                relLookup[rel.id] = OPCPackage.resolveTarget(rel.target, relativeTo: workbookPartPath)
            }
            for child in wbDoc.root.children {
                guard case .element(let elem) = child, pivotLocalTag(elem.name) == "sheets" else {
                    continue
                }
                for sheetNode in elem.children {
                    guard case .element(let sheetElem) = sheetNode, pivotLocalTag(sheetElem.name) == "sheet" else {
                        continue
                    }
                    if let name = sheetElem.attribute(localName: "name"),
                       let relId = sheetElem.attribute(localName: "id"),
                       let resolved = relLookup[relId] {
                        mapping[name] = resolved
                    }
                }
            }
        }
        for (idx, sheet) in workbook.sheets.enumerated() where mapping[sheet.name] == nil {
            mapping[sheet.name] = "/xl/worksheets/sheet\(idx + 1).xml"
        }
        return mapping
    }

    private static func parseStandaloneXML(_ xml: String) throws(OfficeError) -> XMLDocument {
        try XMLTreeParser.parse(xml)
    }

    private static func buildCacheDefinitionXML(
        pivot: PivotTable,
        snapshot: PivotSnapshot,
        recordsRelId: String,
        uses1904: Bool
    ) -> String {
        var xml = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>"
            + "<pivotCacheDefinition xmlns=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\" "
            + "xmlns:r=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships\" "
            + "r:id=\"\(pivotEscapeXMLAttr(recordsRelId))\" refreshOnLoad=\"1\" "
            + "refreshedVersion=\"6\" createdVersion=\"6\" recordCount=\"\(snapshot.allRecords.count)\">"
            + "<cacheSource type=\"worksheet\">"
            + "<worksheetSource ref=\"\(pivot.sourceRange.description)\" "
            + "sheet=\"\(pivotEscapeXMLAttr(pivot.sourceSheetName))\"/>"
            + "</cacheSource>"
            + "<cacheFields count=\"\(snapshot.headers.count)\">"

        for (colIdx, title) in snapshot.headers.enumerated() {
            let items = snapshot.sharedItemsByField[colIdx]
            xml += "<cacheField name=\"\(pivotEscapeXMLAttr(title))\" numFmtId=\"0\">"
            xml += buildSharedItemsXML(items, uses1904: uses1904)
            xml += "</cacheField>"
        }
        xml += "</cacheFields></pivotCacheDefinition>"
        return xml
    }

    private static func buildSharedItemsXML(_ items: [PivotBucketKey], uses1904: Bool) -> String {
        var hasString = false
        var hasNumber = false
        var hasDate = false
        var hasBlank = false
        var allInts = true
        var body = ""

        for item in items {
            switch item {
            case .number(let num):
                hasNumber = true
                if num.rounded(.towardZero) != num {
                    allInts = false
                }
                body += "<n v=\"\(pivotFormatNumber(num))\"/>"
            case .date(let serial):
                hasDate = true
                body += "<d v=\"\(pivotFormatCacheDateTime(serial, uses1904: uses1904))\"/>"
            case .text(let str):
                hasString = true
                body += "<s v=\"\(pivotEscapeXMLAttr(str))\"/>"
            case .boolean(let flag):
                hasString = true
                body += "<b v=\"\(flag ? "1" : "0")\"/>"
            case .error(let code):
                hasString = true
                body += "<e v=\"\(pivotEscapeXMLAttr(code))\"/>"
            case .blank:
                hasBlank = true
                body += "<m/>"
            }
        }

        let typeCategories = (hasString ? 1 : 0) + (hasNumber ? 1 : 0) + (hasDate ? 1 : 0)
        var attrs = ""
        if !hasString {
            attrs += " containsString=\"0\""
        }
        if hasDate && !hasString && !hasNumber {
            attrs += " containsNonDate=\"0\""
        }
        if hasDate {
            attrs += " containsDate=\"1\""
        }
        if hasBlank {
            attrs += " containsBlank=\"1\""
        }
        if typeCategories > 1 {
            attrs += " containsSemiMixedTypes=\"1\" containsMixedTypes=\"1\""
        } else if hasNumber && !hasString {
            attrs += " containsSemiMixedTypes=\"0\""
        }
        if hasNumber {
            attrs += " containsNumber=\"1\""
            if allInts {
                attrs += " containsInteger=\"1\""
            }
        }
        attrs += " count=\"\(items.count)\""
        return body.isEmpty ? "<sharedItems\(attrs)/>" : "<sharedItems\(attrs)>\(body)</sharedItems>"
    }

    private static func buildCacheRecordsXML(snapshot: PivotSnapshot) -> String {
        var xml = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>"
            + "<pivotCacheRecords xmlns=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\" "
            + "xmlns:r=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships\" "
            + "count=\"\(snapshot.allRecords.count)\">"
        for record in snapshot.allRecords {
            xml += "<r>"
            for (colIdx, bucket) in record.enumerated() {
                let sharedIdx = snapshot.sharedIndexMaps[colIdx][bucket] ?? 0
                xml += "<x v=\"\(sharedIdx)\"/>"
            }
            xml += "</r>"
        }
        xml += "</pivotCacheRecords>"
        return xml
    }
}

// MARK: - PivotTableDefinition & Workbook CT_Workbook XML Builders

private extension PivotXMLPackageWriter {
    static func buildPivotTableDefinitionXML(
        pivot: PivotTable,
        cacheId: Int,
        snapshot: PivotSnapshot,
        layout: PivotMaterializedGrid
    ) -> String {
        var xml = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>"
            + "<pivotTableDefinition xmlns=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\" "
            + "name=\"\(pivotEscapeXMLAttr(pivot.name))\" cacheId=\"\(cacheId)\" "
            + "dataOnRows=\"0\" applyNumberFormats=\"0\" applyBorderFormats=\"0\" "
            + "applyFontFormats=\"0\" applyPatternFormats=\"0\" applyAlignmentFormats=\"0\" "
            + "applyWidthHeightFormats=\"1\" dataCaption=\"Values\" updatedVersion=\"6\" "
            + "minRefreshableVersion=\"3\" useAutoFormatting=\"1\" itemPrintTitles=\"1\" "
            + "createdVersion=\"6\" indent=\"0\" compact=\"0\" compactData=\"0\" "
            + "rowGrandTotals=\"\(pivot.showRowGrandTotals ? "1" : "0")\" "
            + "colGrandTotals=\"\(pivot.showColumnGrandTotals ? "1" : "0")\">"

        xml += "<location ref=\"\(layout.range.description)\" "
            + "firstHeaderRow=\"\(layout.firstHeaderRowOffset)\" "
            + "firstDataRow=\"\(layout.firstDataRowOffset)\" "
            + "firstDataCol=\"\(layout.firstDataColOffset)\"/>"

        xml += buildPivotFieldsSection(pivot: pivot, snapshot: snapshot)
        xml += buildRowAxisSections(pivot: pivot, snapshot: snapshot)
        xml += buildColAxisSections(pivot: pivot, snapshot: snapshot)
        xml += buildPageAndDataSections(pivot: pivot, snapshot: snapshot)
        let style = pivot.styleName.isEmpty ? "PivotStyleLight16" : pivot.styleName
        xml += "<pivotTableStyleInfo name=\"\(pivotEscapeXMLAttr(style))\" "
            + "showRowHeaders=\"1\" showColHeaders=\"1\" showRowStripes=\"0\" "
            + "showColStripes=\"0\" showLastColumn=\"1\"/>"
        xml += "</pivotTableDefinition>"
        return xml
    }

    static func buildPivotFieldsSection(pivot: PivotTable, snapshot: PivotSnapshot) -> String {
        let rowSet = Set(snapshot.rowFieldIndices)
        let colSet = Set(snapshot.colFieldIndices)
        let valSet = Set(snapshot.valueFieldIndices)
        var filterByIndex: [Int: PivotTable.FilterField] = [:]
        for (pos, fldIdx) in snapshot.filterFieldIndices.enumerated() {
            filterByIndex[fldIdx] = pivot.filterFields[pos]
        }

        var xml = "<pivotFields count=\"\(snapshot.headers.count)\">"
        for fldIdx in 0..<snapshot.headers.count {
            let axis: String?
            if rowSet.contains(fldIdx) {
                axis = "axisRow"
            } else if colSet.contains(fldIdx) {
                axis = "axisCol"
            } else if filterByIndex[fldIdx] != nil {
                axis = "axisPage"
            } else {
                axis = nil
            }
            let dataAttr = valSet.contains(fldIdx) ? " dataField=\"1\"" : ""

            if let axisName = axis {
                let items = snapshot.sharedItemsByField[fldIdx]
                let selected = filterByIndex[fldIdx]?.selectedValues
                let multiAttr = (selected != nil && (selected?.count ?? 0) != 1) ? " multipleItemSelectionAllowed=\"1\"" : ""
                xml += "<pivotField axis=\"\(axisName)\"\(dataAttr) defaultSubtotal=\"0\" showAll=\"0\"\(multiAttr)>"
                xml += "<items count=\"\(items.count)\">"
                for (itemIdx, bucket) in items.enumerated() {
                    if let allowed = selected, !allowed.contains(bucket.filterToken) {
                        xml += "<item h=\"1\" x=\"\(itemIdx)\"/>"
                    } else {
                        xml += "<item x=\"\(itemIdx)\"/>"
                    }
                }
                xml += "</items></pivotField>"
            } else {
                xml += "<pivotField\(dataAttr) showAll=\"0\"/>"
            }
        }
        xml += "</pivotFields>"
        return xml
    }

    static func buildRowAxisSections(pivot: PivotTable, snapshot: PivotSnapshot) -> String {
        var xml = ""
        if !snapshot.rowFieldIndices.isEmpty {
            xml += "<rowFields count=\"\(snapshot.rowFieldIndices.count)\">"
            for fldIdx in snapshot.rowFieldIndices {
                xml += "<field x=\"\(fldIdx)\"/>"
            }
            xml += "</rowFields>"
        }

        let includeGrand = pivot.showColumnGrandTotals && !snapshot.rowFieldIndices.isEmpty
        let itemCount = snapshot.rowTuples.count + (includeGrand ? 1 : 0)
        xml += "<rowItems count=\"\(max(itemCount, 1))\">"
        for tuple in snapshot.rowTuples {
            if tuple.items.isEmpty {
                xml += "<i/>"
            } else {
                xml += "<i>"
                for (level, bucket) in tuple.items.enumerated() {
                    let fldIdx = snapshot.rowFieldIndices[level]
                    let sharedIdx = snapshot.sharedIndexMaps[fldIdx][bucket] ?? 0
                    xml += "<x v=\"\(sharedIdx)\"/>"
                }
                xml += "</i>"
            }
        }
        if includeGrand {
            xml += "<i t=\"grand\"><x/></i>"
        }
        xml += "</rowItems>"
        return xml
    }

    static func buildColAxisSections(pivot: PivotTable, snapshot: PivotSnapshot) -> String {
        var colFieldTokens: [Int] = snapshot.colFieldIndices
        if pivot.valueFields.count > 1 {
            colFieldTokens.append(-2)
        }
        var xml = ""
        if !colFieldTokens.isEmpty {
            xml += "<colFields count=\"\(colFieldTokens.count)\">"
            for token in colFieldTokens {
                xml += "<field x=\"\(token)\"/>"
            }
            xml += "</colFields>"
        }

        let valCount = max(pivot.valueFields.count, 1)
        let includeGrand = pivot.showRowGrandTotals && !snapshot.colFieldIndices.isEmpty
        var colItemsXML: [String] = []

        for tuple in snapshot.colTuples {
            for valIdx in 0..<valCount {
                if tuple.items.isEmpty && pivot.valueFields.count <= 1 {
                    colItemsXML.append("<i/>")
                } else {
                    var itemTag = "<i>"
                    for (level, bucket) in tuple.items.enumerated() {
                        let fldIdx = snapshot.colFieldIndices[level]
                        let sharedIdx = snapshot.sharedIndexMaps[fldIdx][bucket] ?? 0
                        itemTag += "<x v=\"\(sharedIdx)\"/>"
                    }
                    if pivot.valueFields.count > 1 {
                        itemTag += "<x v=\"\(valIdx)\"/>"
                    }
                    itemTag += "</i>"
                    colItemsXML.append(itemTag)
                }
            }
        }
        if includeGrand {
            for valIdx in 0..<valCount {
                let suffix = pivot.valueFields.count > 1 ? "<x v=\"\(valIdx)\"/>" : "<x/>"
                colItemsXML.append("<i t=\"grand\">\(suffix)</i>")
            }
        }
        if colItemsXML.isEmpty {
            colItemsXML.append("<i/>")
        }
        xml += "<colItems count=\"\(colItemsXML.count)\">\(colItemsXML.joined())</colItems>"
        return xml
    }

    static func buildPageAndDataSections(pivot: PivotTable, snapshot: PivotSnapshot) -> String {
        var xml = ""
        if !pivot.filterFields.isEmpty {
            xml += "<pageFields count=\"\(pivot.filterFields.count)\">"
            for (pos, filterField) in pivot.filterFields.enumerated() {
                let fldIdx = snapshot.filterFieldIndices[pos]
                if let allowed = filterField.selectedValues, allowed.count == 1, let single = allowed.first {
                    let items = snapshot.sharedItemsByField[fldIdx]
                    if let matchIdx = items.firstIndex(where: { $0.filterToken == single }) {
                        xml += "<pageField fld=\"\(fldIdx)\" item=\"\(matchIdx)\" hier=\"-1\"/>"
                        continue
                    }
                }
                xml += "<pageField fld=\"\(fldIdx)\" hier=\"-1\"/>"
            }
            xml += "</pageFields>"
        }

        xml += "<dataFields count=\"\(pivot.valueFields.count)\">"
        for (pos, valField) in pivot.valueFields.enumerated() {
            let fldIdx = snapshot.valueFieldIndices[pos]
            let attrs = "name=\"\(pivotEscapeXMLAttr(valField.resolvedDisplayName))\" "
                + "fld=\"\(fldIdx)\" subtotal=\"\(valField.aggregation.ooxmlFunctionName)\""
            if let numFmt = valField.numberFormat, !numFmt.isEmpty {
                xml += "<dataField \(attrs)><extLst><ext uri=\"\(customDataFieldExtURI)\">"
                    + "<sxlsx:numFmt xmlns:sxlsx=\"urn:swiftoffice:xlsx:pivot\" "
                    + "formatCode=\"\(pivotEscapeXMLAttr(numFmt))\"/>"
                    + "</ext></extLst></dataField>"
            } else {
                xml += "<dataField \(attrs)/>"
            }
        }
        xml += "</dataFields>"
        return xml
    }

    static func injectWorkbookPivotCaches(
        _ caches: [(cacheId: Int, relId: String)],
        into package: inout OPCPackage
    ) throws(OfficeError) {
        guard let rawData = try package.partData(workbookPartPath, limits: .standard),
              let originalXML = String(data: rawData, encoding: .utf8) else {
            throw OfficeError.missingRequiredPart(workbookPartPath)
        }
        let stripped = stripExistingPivotCachesElement(from: originalXML)
        var block = "<pivotCaches>"
        for entry in caches {
            block += "<pivotCache cacheId=\"\(entry.cacheId)\" r:id=\"\(pivotEscapeXMLAttr(entry.relId))\"/>"
        }
        block += "</pivotCaches>"

        let trailingTags = [
            "<smartTagPr", "<smartTagTypes", "<webPublishing",
            "<fileRecoveryPr", "<webPublishObjects", "<extLst", "</workbook>"
        ]
        var insertIndex = stripped.endIndex
        for marker in trailingTags {
            if let found = stripped.range(of: marker), found.lowerBound < insertIndex {
                insertIndex = found.lowerBound
            }
        }
        var updated = stripped
        updated.insert(contentsOf: block, at: insertIndex)
        let doc = try parseStandaloneXML(updated)
        try package.setXMLPart(workbookPartPath, contentType: workbookMainContentType, document: doc)
    }

    static func stripExistingPivotCachesElement(from xml: String) -> String {
        var working = xml
        if let openRange = working.range(of: "<pivotCaches"),
           let closeRange = working.range(of: "</pivotCaches>", range: openRange.lowerBound..<working.endIndex) {
            working.removeSubrange(openRange.lowerBound..<closeRange.upperBound)
        } else if let selfClose = working.range(of: "<pivotCaches/>") {
            working.removeSubrange(selfClose)
        }
        return working
    }
}

// MARK: - Shared Pivot & Sparkline XML Formatting Primitives

private func pivotLocalTag(_ qualifiedName: String) -> Substring {
    if let colon = qualifiedName.firstIndex(of: ":") {
        return qualifiedName[qualifiedName.index(after: colon)...]
    }
    return Substring(qualifiedName)
}

private func pivotEscapeXMLAttr(_ value: String) -> String {
    var result = ""
    result.reserveCapacity(value.count)
    for scalar in value.unicodeScalars {
        switch scalar {
        case "&":
            result.append("&amp;")
        case "<":
            result.append("&lt;")
        case ">":
            result.append("&gt;")
        case "\"":
            result.append("&quot;")
        default:
            result.unicodeScalars.append(scalar)
        }
    }
    return result
}

private func pivotFormatNumber(_ value: Double) -> String {
    if value.rounded(.towardZero) == value, abs(value) < 9_007_199_254_740_992.0 {
        return String(Int64(value))
    }
    return String(value)
}

private func pivotFormatCacheDateTime(_ serial: Double, uses1904: Bool) -> String {
    let date = pivotSerialToUTCDate(serial, uses1904: uses1904)
    let totalSeconds = Int64(date.timeIntervalSince1970.rounded())
    var days = Int(totalSeconds / 86_400)
    var rem = Int(totalSeconds % 86_400)
    if rem < 0 {
        days -= 1
        rem += 86_400
    }
    let shifted = days + 719_468
    let era = (shifted >= 0 ? shifted : shifted - 146_096) / 146_097
    let doe = shifted - era * 146_097
    let yoe = (doe - doe / 1_460 + doe / 36_524 - doe / 146_096) / 365
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
    let monthPrime = (5 * doy + 2) / 153
    let day = doy - (153 * monthPrime + 2) / 5 + 1
    let month = monthPrime + (monthPrime < 10 ? 3 : -9)
    let year = yoe + era * 400 + (month <= 2 ? 1 : 0)
    let hour = rem / 3_600
    let minute = (rem % 3_600) / 60
    let second = rem % 60
    let pad = { (num: Int) -> String in num < 10 ? "0\(num)" : "\(num)" }
    let yearPad = String(format: "%04d", year)
    return "\(yearPad)-\(pad(month))-\(pad(day))T\(pad(hour)):\(pad(minute)):\(pad(second))"
}

// MARK: - ECMA-376 PivotTable OPC Package Reader

private enum PivotXMLPackageReader {
    private static let workbookPartPath = "/xl/workbook.xml"

    private struct ParsedCacheInfo {
        let sourceSheetName: String
        let sourceRange: CellRange
        let fieldNames: [String]
        let sharedTokens: [[String]]
    }

    static func readAll(
        from package: OPCPackage,
        sheets: [Worksheet],
        limits: SecurityLimits
    ) throws(OfficeError) -> [PivotTable] {
        let wbContext = try loadWorkbookContext(from: package, sheets: sheets, limits: limits)
        var results: [PivotTable] = []
        var visitedPivotPaths: Set<String> = []

        for sheetEntry in wbContext.orderedSheets {
            for rel in package.relationships(for: sheetEntry.path)
            where !rel.isExternal && rel.type.hasSuffix("/pivotTable") {
                let pivotPath = OPCPackage.resolveTarget(rel.target, relativeTo: sheetEntry.path)
                guard visitedPivotPaths.insert(pivotPath).inserted,
                      let pivotDoc = try package.xmlPart(pivotPath, limits: limits) else {
                    continue
                }
                guard let cachePath = resolveCachePath(
                    pivotPath: pivotPath,
                    pivotRoot: pivotDoc.root,
                    cacheById: wbContext.cachePathsById,
                    in: package
                ),
                let cacheDoc = try package.xmlPart(cachePath, limits: limits),
                let cacheInfo = parseCacheDefinition(cacheDoc.root) else {
                    continue
                }
                if let parsed = parsePivotDefinition(
                    pivotDoc.root,
                    targetSheetName: sheetEntry.name,
                    cache: cacheInfo
                ) {
                    results.append(parsed)
                }
            }
        }
        return results
    }

    private static func loadWorkbookContext(
        from package: OPCPackage,
        sheets: [Worksheet],
        limits: SecurityLimits
    ) throws(OfficeError) -> (orderedSheets: [(name: String, path: String)], cachePathsById: [String: String]) {
        var relTargets: [String: String] = [:]
        for rel in package.relationships(for: workbookPartPath) where !rel.isExternal {
            relTargets[rel.id] = OPCPackage.resolveTarget(rel.target, relativeTo: workbookPartPath)
        }
        var orderedSheets: [(name: String, path: String)] = []
        var cachePathsById: [String: String] = [:]

        if let wbDoc = try package.xmlPart(workbookPartPath, limits: limits) {
            for child in wbDoc.root.children {
                guard case .element(let section) = child else {
                    continue
                }
                let tag = pivotLocalTag(section.name)
                if tag == "sheets" {
                    var idx = 1
                    for node in section.children {
                        guard case .element(let elem) = node, pivotLocalTag(elem.name) == "sheet" else {
                            continue
                        }
                        let name = elem.attribute(localName: "name") ?? "Sheet\(idx)"
                        let relId = elem.attribute(localName: "id") ?? ""
                        let path = relTargets[relId] ?? "/xl/worksheets/sheet\(idx).xml"
                        orderedSheets.append((name, path))
                        idx += 1
                    }
                } else if tag == "pivotCaches" {
                    for node in section.children {
                        guard case .element(let elem) = node, pivotLocalTag(elem.name) == "pivotCache" else {
                            continue
                        }
                        if let cacheId = elem.attribute(localName: "cacheId"),
                           let relId = elem.attribute(localName: "id"),
                           let path = relTargets[relId] {
                            cachePathsById[cacheId] = path
                        }
                    }
                }
            }
        }
        if orderedSheets.isEmpty {
            for (offset, sheet) in sheets.enumerated() {
                orderedSheets.append((sheet.name, "/xl/worksheets/sheet\(offset + 1).xml"))
            }
        }
        return (orderedSheets, cachePathsById)
    }

    private static func resolveCachePath(
        pivotPath: String,
        pivotRoot: XMLElement,
        cacheById: [String: String],
        in package: OPCPackage
    ) -> String? {
        for rel in package.relationships(for: pivotPath)
        where !rel.isExternal && rel.type.hasSuffix("/pivotCacheDefinition") {
            return OPCPackage.resolveTarget(rel.target, relativeTo: pivotPath)
        }
        if let cacheId = pivotRoot.attribute(localName: "cacheId") {
            return cacheById[cacheId]
        }
        return nil
    }

    private static func parseCacheDefinition(_ root: XMLElement) -> ParsedCacheInfo? {
        var sourceSheet = ""
        var sourceRef = ""
        var fieldNames: [String] = []
        var sharedTokens: [[String]] = []

        for child in root.children {
            guard case .element(let section) = child else {
                continue
            }
            let tag = pivotLocalTag(section.name)
            if tag == "cacheSource" {
                for srcNode in section.children {
                    if case .element(let wsElem) = srcNode, pivotLocalTag(wsElem.name) == "worksheetSource" {
                        sourceSheet = wsElem.attribute(localName: "sheet") ?? ""
                        sourceRef = wsElem.attribute(localName: "ref") ?? ""
                    }
                }
            } else if tag == "cacheFields" {
                for fldNode in section.children {
                    guard case .element(let fldElem) = fldNode, pivotLocalTag(fldElem.name) == "cacheField" else {
                        continue
                    }
                    fieldNames.append(fldElem.attribute(localName: "name") ?? "Column\(fieldNames.count + 1)")
                    sharedTokens.append(parseSharedItemTokens(from: fldElem))
                }
            }
        }
        guard !sourceSheet.isEmpty, let parsedRange = try? CellRange(sourceRef) else {
            return nil
        }
        return ParsedCacheInfo(
            sourceSheetName: sourceSheet,
            sourceRange: parsedRange,
            fieldNames: fieldNames,
            sharedTokens: sharedTokens
        )
    }

    private static func parseSharedItemTokens(from cacheFieldElem: XMLElement) -> [String] {
        var tokens: [String] = []
        for child in cacheFieldElem.children {
            guard case .element(let sharedElem) = child, pivotLocalTag(sharedElem.name) == "sharedItems" else {
                continue
            }
            for itemChild in sharedElem.children {
                guard case .element(let itemElem) = itemChild else {
                    continue
                }
                let itemTag = pivotLocalTag(itemElem.name)
                if itemTag == "m" {
                    tokens.append("")
                } else if itemTag == "b" {
                    let raw = itemElem.attribute(localName: "v") ?? "0"
                    tokens.append((raw == "1" || raw.lowercased() == "true") ? "TRUE" : "FALSE")
                } else {
                    tokens.append(itemElem.attribute(localName: "v") ?? "")
                }
            }
        }
        return tokens
    }

    private static func parsePivotDefinition(
        _ root: XMLElement,
        targetSheetName: String,
        cache: ParsedCacheInfo
    ) -> PivotTable? {
        let name = root.attribute(localName: "name") ?? "PivotTable1"
        let rowGrand = parseXMLBool(root.attribute(localName: "rowGrandTotals"), defaultValue: true)
        let colGrand = parseXMLBool(root.attribute(localName: "colGrandTotals"), defaultValue: true)

        var origin: CellAddress?
        var rowFields: [String] = []
        var colFields: [String] = []
        var valueFields: [PivotTable.ValueField] = []
        var pageEntries: [(fld: Int, singleItem: Int?)] = []
        var hiddenByField: [Int: Set<Int>] = [:]
        var styleName = "PivotStyleLight16"

        for child in root.children {
            guard case .element(let section) = child else {
                continue
            }
            switch pivotLocalTag(section.name) {
            case "location":
                if let ref = section.attribute(localName: "ref") {
                    origin = (try? CellRange(ref).start) ?? (try? CellAddress(ref))
                }
            case "pivotFields":
                hiddenByField = parseHiddenFieldItems(section)
            case "rowFields":
                rowFields = parseAxisFieldNames(section, fieldNames: cache.fieldNames)
            case "colFields":
                colFields = parseAxisFieldNames(section, fieldNames: cache.fieldNames)
            case "pageFields":
                pageEntries = parsePageFieldEntries(section)
            case "dataFields":
                valueFields = parseDataFields(section, fieldNames: cache.fieldNames)
            case "pivotTableStyleInfo":
                if let parsedStyle = section.attribute(localName: "name"), !parsedStyle.isEmpty {
                    styleName = parsedStyle
                }
            default:
                break
            }
        }

        guard let resolvedOrigin = origin else {
            return nil
        }
        let filters = reconstructFilterFields(
            entries: pageEntries,
            hiddenByField: hiddenByField,
            cache: cache
        )
        return PivotTable(
            name: name,
            sourceSheetName: cache.sourceSheetName,
            sourceRange: cache.sourceRange,
            targetSheetName: targetSheetName,
            targetOrigin: resolvedOrigin,
            rowFields: rowFields,
            columnFields: colFields,
            valueFields: valueFields,
            filterFields: filters,
            showRowGrandTotals: rowGrand,
            showColumnGrandTotals: colGrand,
            styleName: styleName
        )
    }

    private static func parseHiddenFieldItems(_ pivotFieldsElem: XMLElement) -> [Int: Set<Int>] {
        var result: [Int: Set<Int>] = [:]
        var fldIdx = 0
        for child in pivotFieldsElem.children {
            guard case .element(let pfElem) = child, pivotLocalTag(pfElem.name) == "pivotField" else {
                continue
            }
            var hidden: Set<Int> = []
            for sub in pfElem.children {
                guard case .element(let itemsElem) = sub, pivotLocalTag(itemsElem.name) == "items" else {
                    continue
                }
                for itemNode in itemsElem.children {
                    guard case .element(let itemElem) = itemNode, pivotLocalTag(itemElem.name) == "item" else {
                        continue
                    }
                    if parseXMLBool(itemElem.attribute(localName: "h"), defaultValue: false),
                       let xStr = itemElem.attribute(localName: "x"),
                       let xIdx = Int(xStr) {
                        hidden.insert(xIdx)
                    }
                }
            }
            if !hidden.isEmpty {
                result[fldIdx] = hidden
            }
            fldIdx += 1
        }
        return result
    }

    private static func parseAxisFieldNames(_ section: XMLElement, fieldNames: [String]) -> [String] {
        var names: [String] = []
        for child in section.children {
            guard case .element(let elem) = child, pivotLocalTag(elem.name) == "field" else {
                continue
            }
            if let xStr = elem.attribute(localName: "x"),
               let idx = Int(xStr),
               fieldNames.indices.contains(idx) {
                names.append(fieldNames[idx])
            }
        }
        return names
    }

    private static func parsePageFieldEntries(_ section: XMLElement) -> [(fld: Int, singleItem: Int?)] {
        var entries: [(fld: Int, singleItem: Int?)] = []
        for child in section.children {
            guard case .element(let elem) = child, pivotLocalTag(elem.name) == "pageField" else {
                continue
            }
            if let fldStr = elem.attribute(localName: "fld"), let fld = Int(fldStr) {
                let single = elem.attribute(localName: "item").flatMap(Int.init)
                entries.append((fld, single))
            }
        }
        return entries
    }

    private static func parseDataFields(_ section: XMLElement, fieldNames: [String]) -> [PivotTable.ValueField] {
        var fields: [PivotTable.ValueField] = []
        for child in section.children {
            guard case .element(let elem) = child, pivotLocalTag(elem.name) == "dataField" else {
                continue
            }
            guard let fldStr = elem.attribute(localName: "fld"),
                  let fldIdx = Int(fldStr),
                  fieldNames.indices.contains(fldIdx) else {
                continue
            }
            let colName = fieldNames[fldIdx]
            let aggToken = elem.attribute(localName: "subtotal") ?? "sum"
            let agg = PivotTable.Aggregation(ooxmlFunctionName: aggToken) ?? .sum
            let rawDisplay = elem.attribute(localName: "name")
            let defaultTitle = "\(agg.defaultHeaderPrefix)\(colName)"
            let displayName = (rawDisplay == nil || rawDisplay == defaultTitle) ? nil : rawDisplay
            let numFmt = extractCustomNumberFormat(from: elem)
            fields.append(
                PivotTable.ValueField(
                    sourceColumn: colName,
                    displayName: displayName,
                    aggregation: agg,
                    numberFormat: numFmt
                )
            )
        }
        return fields
    }

    private static func extractCustomNumberFormat(from dataFieldElem: XMLElement) -> String? {
        for child in dataFieldElem.children {
            guard case .element(let extLst) = child, pivotLocalTag(extLst.name) == "extLst" else {
                continue
            }
            for extNode in extLst.children {
                guard case .element(let extElem) = extNode, pivotLocalTag(extElem.name) == "ext" else {
                    continue
                }
                for inner in extElem.children {
                    if case .element(let fmtElem) = inner,
                       pivotLocalTag(fmtElem.name) == "numFmt",
                       let code = fmtElem.attribute(localName: "formatCode"),
                       !code.isEmpty {
                        return code
                    }
                }
            }
        }
        return nil
    }

    private static func reconstructFilterFields(
        entries: [(fld: Int, singleItem: Int?)],
        hiddenByField: [Int: Set<Int>],
        cache: ParsedCacheInfo
    ) -> [PivotTable.FilterField] {
        var filters: [PivotTable.FilterField] = []
        for entry in entries where cache.fieldNames.indices.contains(entry.fld) {
            let colName = cache.fieldNames[entry.fld]
            let tokens = cache.sharedTokens[entry.fld]
            if let singleIdx = entry.singleItem, tokens.indices.contains(singleIdx) {
                filters.append(PivotTable.FilterField(sourceColumn: colName, selectedValues: [tokens[singleIdx]]))
            } else if let hidden = hiddenByField[entry.fld], !hidden.isEmpty {
                var selected: Set<String> = []
                for (idx, token) in tokens.enumerated() where !hidden.contains(idx) {
                    selected.insert(token)
                }
                filters.append(PivotTable.FilterField(sourceColumn: colName, selectedValues: selected))
            } else {
                filters.append(PivotTable.FilterField(sourceColumn: colName, selectedValues: nil))
            }
        }
        return filters
    }

    private static func parseXMLBool(_ raw: String?, defaultValue: Bool) -> Bool {
        guard let raw else {
            return defaultValue
        }
        return raw == "1" || raw.lowercased() == "true"
    }
}

// MARK: - First-Class SparklineGroup Model, [MS-XLSX] x14 Codec & Vector Renderer

/// First-class `[MS-XLSX]` `x14:sparklineGroup` specification for in-cell data visualizations.
public struct SparklineGroup: Sendable, Hashable, Codable {
    /// Sparkline chart geometry (`line`, `column`, or win/loss `stacked`).
    public enum Kind: String, Sendable, Hashable, Codable, CaseIterable {
        case line
        case column
        case stacked
    }

    public typealias SparklineType = Kind

    /// Treatment of blank or missing cells in a sparkline source series.
    public enum EmptyCellDisplay: String, Sendable, Hashable, Codable, CaseIterable {
        case gap
        case zero
        case span
    }

    /// Individual sparkline cell placement and source data range formula.
    public struct Item: Sendable, Hashable, Codable {
        private enum CodingKeys: String, CodingKey {
            case location
            case formula
        }

        public var location: CellAddress
        public var formula: String

        public init(location: CellAddress, formula: String) {
            self.location = location
            self.formula = formula
        }

        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            let locString = try container.decode(String.self, forKey: .location)
            self.location = try CellAddress(locString)
            self.formula = try container.decode(String.self, forKey: .formula)
        }

        public func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(location.description, forKey: .location)
            try container.encode(formula, forKey: .formula)
        }
    }

    public var type: Kind
    public var items: [Item]
    public var seriesColor: String
    public var negativeColor: String
    public var axisColor: String
    public var markersColor: String
    public var firstPointColor: String
    public var lastPointColor: String
    public var highPointColor: String
    public var lowPointColor: String
    public var showMarkers: Bool
    public var showHighPoint: Bool
    public var showLowPoint: Bool
    public var showFirstPoint: Bool
    public var showLastPoint: Bool
    public var showNegativePoints: Bool
    public var showAxis: Bool
    public var displayHidden: Bool
    public var rightToLeft: Bool
    public var lineWeight: Double
    public var displayEmptyCellsAs: EmptyCellDisplay

    public init(
        type: Kind = .line,
        items: [Item],
        seriesColor: String = "376092",
        negativeColor: String = "D00000",
        axisColor: String = "000000",
        markersColor: String = "D00000",
        firstPointColor: String = "D00000",
        lastPointColor: String = "D00000",
        highPointColor: String = "D00000",
        lowPointColor: String = "D00000",
        showMarkers: Bool = false,
        showHighPoint: Bool = false,
        showLowPoint: Bool = false,
        showFirstPoint: Bool = false,
        showLastPoint: Bool = false,
        showNegativePoints: Bool = false,
        showAxis: Bool = false,
        displayHidden: Bool = false,
        rightToLeft: Bool = false,
        lineWeight: Double = 0.75,
        displayEmptyCellsAs: EmptyCellDisplay = .gap
    ) {
        self.type = type
        self.items = items
        self.seriesColor = seriesColor
        self.negativeColor = negativeColor
        self.axisColor = axisColor
        self.markersColor = markersColor
        self.firstPointColor = firstPointColor
        self.lastPointColor = lastPointColor
        self.highPointColor = highPointColor
        self.lowPointColor = lowPointColor
        self.showMarkers = showMarkers
        self.showHighPoint = showHighPoint
        self.showLowPoint = showLowPoint
        self.showFirstPoint = showFirstPoint
        self.showLastPoint = showLastPoint
        self.showNegativePoints = showNegativePoints
        self.showAxis = showAxis
        self.displayHidden = displayHidden
        self.rightToLeft = rightToLeft
        self.lineWeight = lineWeight
        self.displayEmptyCellsAs = displayEmptyCellsAs
    }
}

// MARK: - [MS-XLSX] x14:sparklineGroups XML Codec

/// Serializer and parser for worksheet `<ext uri="{05C60535-1F16-4FD2-B633-F4F36F0B64E0}">` sparkline extensions.
public enum SparklineXMLCodec {
    public static let extensionURI = "{05C60535-1F16-4FD2-B633-F4F36F0B64E0}"
    public static let x14Namespace = "http://schemas.microsoft.com/office/spreadsheetml/2009/9/main"
    public static let xmNamespace = "http://schemas.microsoft.com/office/excel/2006/main"

    /// Serializes sparkline groups into a worksheet `<ext>` `XMLElement`.
    public static func serializeExtension(
        _ groups: [SparklineGroup]
    ) throws(OfficeError) -> SwiftOfficeCore.XMLElement {
        let xml = serializeExtensionXML(groups)
        return try XMLTreeParser.parse(xml).root
    }

    /// Serializes sparkline groups into the `[MS-XLSX]` `<ext uri="{05C60535-1F16-4FD2-B633-F4F36F0B64E0}">` XML string.
    public static func serializeExtensionXML(_ groups: [SparklineGroup]) -> String {
        var xml = "<ext xmlns=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\" "
            + "uri=\"\(extensionURI)\" "
            + "xmlns:x14=\"\(x14Namespace)\" xmlns:xm=\"\(xmNamespace)\">"
            + "<x14:sparklineGroups xmlns:xm=\"\(xmNamespace)\">"
        for group in groups where !group.items.isEmpty {
            xml += buildGroupXML(group)
        }
        xml += "</x14:sparklineGroups></ext>"
        return xml
    }

    /// Parses all ``SparklineGroup`` definitions from a `<worksheet>`, `<extLst>`, `<ext>`, or `<x14:sparklineGroups>` element.
    public static func parse(from element: SwiftOfficeCore.XMLElement) -> [SparklineGroup] {
        var collected: [SparklineGroup] = []
        collectSparklineGroups(in: element, into: &collected)
        return collected
    }

    private static func buildGroupXML(_ group: SparklineGroup) -> String {
        var attrs = ""
        if group.type != .line {
            attrs += " type=\"\(group.type.rawValue)\""
        }
        if abs(group.lineWeight - 0.75) > 0.0001 {
            attrs += " lineWeight=\"\(pivotFormatNumber(group.lineWeight))\""
        }
        attrs += " displayEmptyCellsAs=\"\(group.displayEmptyCellsAs.rawValue)\""
        if group.showMarkers { attrs += " markers=\"1\"" }
        if group.showHighPoint { attrs += " high=\"1\"" }
        if group.showLowPoint { attrs += " low=\"1\"" }
        if group.showFirstPoint { attrs += " first=\"1\"" }
        if group.showLastPoint { attrs += " last=\"1\"" }
        if group.showNegativePoints { attrs += " negative=\"1\"" }
        if group.showAxis { attrs += " displayXAxis=\"1\"" }
        if group.displayHidden { attrs += " displayHidden=\"1\"" }
        if group.rightToLeft { attrs += " rightToLeft=\"1\"" }

        var xml = "<x14:sparklineGroup\(attrs)>"
        xml += "<x14:colorSeries rgb=\"\(toARGBHex(group.seriesColor))\"/>"
        xml += "<x14:colorNegative rgb=\"\(toARGBHex(group.negativeColor))\"/>"
        xml += "<x14:colorAxis rgb=\"\(toARGBHex(group.axisColor))\"/>"
        xml += "<x14:colorMarkers rgb=\"\(toARGBHex(group.markersColor))\"/>"
        xml += "<x14:colorFirst rgb=\"\(toARGBHex(group.firstPointColor))\"/>"
        xml += "<x14:colorLast rgb=\"\(toARGBHex(group.lastPointColor))\"/>"
        xml += "<x14:colorHigh rgb=\"\(toARGBHex(group.highPointColor))\"/>"
        xml += "<x14:colorLow rgb=\"\(toARGBHex(group.lowPointColor))\"/>"
        xml += "<x14:sparklines>"
        for item in group.items {
            let cleanFormula = item.formula.hasPrefix("=") ? String(item.formula.dropFirst()) : item.formula
            xml += "<x14:sparkline>"
                + "<xm:f>\(escapeXMLBody(cleanFormula))</xm:f>"
                + "<xm:sqref>\(item.location.description)</xm:sqref>"
                + "</x14:sparkline>"
        }
        xml += "</x14:sparklines></x14:sparklineGroup>"
        return xml
    }

    private static func collectSparklineGroups(in node: XMLElement, into output: inout [SparklineGroup]) {
        let local = pivotLocalTag(node.name)
        if local == "sparklineGroup" {
            if let parsed = parseSingleGroup(node) {
                output.append(parsed)
            }
            return
        }
        if local == "ext",
           let uri = node.attribute(localName: "uri"),
           uri.caseInsensitiveCompare(extensionURI) != .orderedSame {
            return
        }
        for child in node.children {
            if case .element(let sub) = child {
                collectSparklineGroups(in: sub, into: &output)
            }
        }
    }

    private static func parseSingleGroup(_ elem: XMLElement) -> SparklineGroup? {
        let kind = SparklineGroup.Kind(rawValue: elem.attribute(localName: "type") ?? "line") ?? .line
        let emptyMode = SparklineGroup.EmptyCellDisplay(
            rawValue: elem.attribute(localName: "displayEmptyCellsAs") ?? "gap"
        ) ?? .gap
        let weight = elem.attribute(localName: "lineWeight").flatMap(Double.init) ?? 0.75

        var group = SparklineGroup(
            type: kind,
            items: [],
            showMarkers: flagAttr(elem, "markers"),
            showHighPoint: flagAttr(elem, "high"),
            showLowPoint: flagAttr(elem, "low"),
            showFirstPoint: flagAttr(elem, "first"),
            showLastPoint: flagAttr(elem, "last"),
            showNegativePoints: flagAttr(elem, "negative"),
            showAxis: flagAttr(elem, "displayXAxis"),
            displayHidden: flagAttr(elem, "displayHidden"),
            rightToLeft: flagAttr(elem, "rightToLeft"),
            lineWeight: weight,
            displayEmptyCellsAs: emptyMode
        )

        for child in elem.children {
            guard case .element(let sub) = child else {
                continue
            }
            let tag = pivotLocalTag(sub.name)
            if tag == "sparklines" {
                group.items = parseSparklineItems(sub)
            } else if let rgb = sub.attribute(localName: "rgb").map(fromARGBHex) {
                applyParsedColor(tag: tag, rgb: rgb, into: &group)
            }
        }
        return group.items.isEmpty ? nil : group
    }

    private static func applyParsedColor(tag: Substring, rgb: String, into group: inout SparklineGroup) {
        switch tag {
        case "colorSeries": group.seriesColor = rgb
        case "colorNegative": group.negativeColor = rgb
        case "colorAxis": group.axisColor = rgb
        case "colorMarkers": group.markersColor = rgb
        case "colorFirst": group.firstPointColor = rgb
        case "colorLast": group.lastPointColor = rgb
        case "colorHigh": group.highPointColor = rgb
        case "colorLow": group.lowPointColor = rgb
        default: break
        }
    }

    private static func parseSparklineItems(_ container: XMLElement) -> [SparklineGroup.Item] {
        var items: [SparklineGroup.Item] = []
        for child in container.children {
            guard case .element(let spElem) = child, pivotLocalTag(spElem.name) == "sparkline" else {
                continue
            }
            var formulaText = ""
            var sqrefText = ""
            for node in spElem.children {
                guard case .element(let leaf) = node else {
                    continue
                }
                let leafTag = pivotLocalTag(leaf.name)
                if leafTag == "f" {
                    formulaText = directText(of: leaf).trimmingCharacters(in: .whitespacesAndNewlines)
                } else if leafTag == "sqref" {
                    sqrefText = directText(of: leaf).trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }
            let firstToken = sqrefText.split(separator: " ").first.map(String.init) ?? sqrefText
            if !formulaText.isEmpty, let addr = try? CellAddress(firstToken) {
                items.append(SparklineGroup.Item(location: addr, formula: formulaText))
            }
        }
        return items
    }

    private static func directText(of elem: XMLElement) -> String {
        var text = ""
        for child in elem.children {
            if case .text(let chunk) = child {
                text.append(chunk)
            }
        }
        return text
    }

    private static func flagAttr(_ elem: XMLElement, _ name: String) -> Bool {
        guard let raw = elem.attribute(localName: name) else {
            return false
        }
        return raw == "1" || raw.lowercased() == "true"
    }

    fileprivate static func toRGBHex(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: CharacterSet(charactersIn: "# ")).uppercased()
        if trimmed.count == 8 {
            return String(trimmed.dropFirst(2))
        }
        return trimmed.count == 6 ? trimmed : "376092"
    }

    private static func toARGBHex(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: CharacterSet(charactersIn: "# ")).uppercased()
        if trimmed.count == 8 {
            return trimmed
        }
        return "FF\(toRGBHex(trimmed))"
    }

    private static func fromARGBHex(_ raw: String) -> String {
        let upper = raw.trimmingCharacters(in: CharacterSet(charactersIn: "# ")).uppercased()
        if upper.count == 8, upper.hasPrefix("FF") {
            return String(upper.dropFirst(2))
        }
        return upper
    }

    private static func escapeXMLBody(_ text: String) -> String {
        var out = ""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "&": out.append("&amp;")
            case "<": out.append("&lt;")
            case ">": out.append("&gt;")
            default: out.unicodeScalars.append(scalar)
            }
        }
        return out
    }
}

// MARK: - Sparkline Vector Cell Renderer

/// Renders a single sparkline cell into crisp `SwiftOfficeRender` vector primitives inside `cellFrame`.
public func renderSparklineElements(
    group: SparklineGroup,
    item: SparklineGroup.Item,
    values: [Double?],
    cellFrame: SlideFrame
) -> [SlideElement] {
    _ = item
    let totalWidth = cellFrame.width.points
    let totalHeight = cellFrame.height.points
    guard totalWidth > 2.0, totalHeight > 2.0, !values.isEmpty else {
        return []
    }
    return SparklineVectorPlotter.render(group: group, values: values, cellFrame: cellFrame)
}

private enum SparklineVectorPlotter {
    struct PointSummary {
        let normalized: [Double?]
        let firstIdx: Int?
        let lastIdx: Int?
        let highVal: Double
        let lowVal: Double
    }

    static func render(group: SparklineGroup, values: [Double?], cellFrame: SlideFrame) -> [SlideElement] {
        let summary = summarize(values: values, emptyMode: group.displayEmptyCellsAs)
        guard summary.firstIdx != nil else {
            return []
        }

        let padX = min(2.5, cellFrame.width.points * 0.08)
        let padY = min(2.5, cellFrame.height.points * 0.14)
        let plotX = cellFrame.x.points + padX
        let plotY = cellFrame.y.points + padY
        let plotW = max(1.0, cellFrame.width.points - padX * 2.0)
        let plotH = max(1.0, cellFrame.height.points - padY * 2.0)
        let box = (x: plotX, y: plotY, w: plotW, h: plotH)

        var elements: [SlideElement] = []
        switch group.type {
        case .line:
            appendLineSparkline(group: group, summary: summary, box: box, into: &elements)
        case .column:
            appendColumnSparkline(group: group, summary: summary, box: box, into: &elements)
        case .stacked:
            appendStackedSparkline(group: group, summary: summary, box: box, into: &elements)
        }
        return elements
    }

    private static func summarize(
        values: [Double?],
        emptyMode: SparklineGroup.EmptyCellDisplay
    ) -> PointSummary {
        let normalized: [Double?] = values.map { raw in
            if let num = raw, num.isFinite {
                return num
            }
            return emptyMode == .zero ? 0.0 : nil
        }
        var firstIdx: Int?
        var lastIdx: Int?
        var highVal = -Double.greatestFiniteMagnitude
        var lowVal = Double.greatestFiniteMagnitude

        for (idx, entry) in normalized.enumerated() {
            guard let val = entry else {
                continue
            }
            if firstIdx == nil {
                firstIdx = idx
            }
            lastIdx = idx
            highVal = max(highVal, val)
            lowVal = min(lowVal, val)
        }
        return PointSummary(normalized: normalized, firstIdx: firstIdx, lastIdx: lastIdx, highVal: highVal, lowVal: lowVal)
    }

    private static func slotX(
        index: Int,
        count: Int,
        rightToLeft: Bool,
        box: (x: Double, y: Double, w: Double, h: Double)
    ) -> Double {
        guard count > 1 else {
            return box.x + box.w * 0.5
        }
        let visualIdx = rightToLeft ? (count - 1 - index) : index
        return box.x + (Double(visualIdx) / Double(count - 1)) * box.w
    }

    private static func appendAxisLine(
        yPos: Double,
        group: SparklineGroup,
        box: (x: Double, y: Double, w: Double, h: Double),
        into out: inout [SlideElement]
    ) {
        guard group.showAxis else {
            return
        }
        let frame = SlideFrame(x: .pt(box.x), y: .pt(yPos), width: .pt(box.w), height: .pt(0.0))
        let stroke = StrokeStyle(width: .pt(0.5), color: .hex(SparklineXMLCodec.toRGBHex(group.axisColor)))
        out.append(.connector(Connector(frame: frame, stroke: stroke, isFlippedHorizontally: false, isFlippedVertically: false)))
    }

    private static func appendLineSparkline(
        group: SparklineGroup,
        summary: PointSummary,
        box: (x: Double, y: Double, w: Double, h: Double),
        into out: inout [SlideElement]
    ) {
        let minBound = group.showAxis ? min(0.0, summary.lowVal) : summary.lowVal
        let maxBound = group.showAxis ? max(0.0, summary.highVal) : summary.highVal
        let span = maxBound - minBound
        let mapY = { (val: Double) -> Double in
            span <= 1e-12 ? (box.y + box.h * 0.5) : (box.y + box.h - ((val - minBound) / span) * box.h)
        }
        appendAxisLine(yPos: mapY(0.0), group: group, box: box, into: &out)

        let count = summary.normalized.count
        let stroke = StrokeStyle(
            width: .pt(max(0.5, group.lineWeight)),
            color: .hex(SparklineXMLCodec.toRGBHex(group.seriesColor))
        )
        var prevPoint: (x: Double, y: Double)?

        for (idx, entry) in summary.normalized.enumerated() {
            guard let val = entry else {
                if group.displayEmptyCellsAs == .gap {
                    prevPoint = nil
                }
                continue
            }
            let cur = (x: slotX(index: idx, count: count, rightToLeft: group.rightToLeft, box: box), y: mapY(val))
            if let prev = prevPoint {
                let segFrame = SlideFrame(
                    x: .pt(min(prev.x, cur.x)),
                    y: .pt(min(prev.y, cur.y)),
                    width: .pt(abs(cur.x - prev.x)),
                    height: .pt(abs(cur.y - prev.y))
                )
                out.append(
                    .connector(
                        Connector(
                            frame: segFrame,
                            stroke: stroke,
                            isFlippedHorizontally: cur.x < prev.x,
                            isFlippedVertically: cur.y < prev.y
                        )
                    )
                )
            }
            prevPoint = cur
        }

        let dotRadius = max(1.2, group.lineWeight * 1.25)
        for (idx, entry) in summary.normalized.enumerated() {
            guard let val = entry,
                  let markerHex = resolveHighlightColor(index: idx, value: val, group: group, summary: summary, forLineMarker: true) else {
                continue
            }
            let centerX = slotX(index: idx, count: count, rightToLeft: group.rightToLeft, box: box)
            let centerY = mapY(val)
            let dotFrame = SlideFrame(
                x: .pt(centerX - dotRadius),
                y: .pt(centerY - dotRadius),
                width: .pt(dotRadius * 2.0),
                height: .pt(dotRadius * 2.0)
            )
            out.append(.shape(AutoShape(frame: dotFrame, fill: .solid(.hex(markerHex)))))
        }
    }

    private static func appendColumnSparkline(
        group: SparklineGroup,
        summary: PointSummary,
        box: (x: Double, y: Double, w: Double, h: Double),
        into out: inout [SlideElement]
    ) {
        let minBound = min(0.0, summary.lowVal)
        let maxBound = max(0.0, summary.highVal)
        let span = max(maxBound - minBound, 1e-12)
        let zeroY = box.y + box.h - ((0.0 - minBound) / span) * box.h
        appendAxisLine(yPos: zeroY, group: group, box: box, into: &out)

        let count = summary.normalized.count
        let slotStep = box.w / Double(max(count, 1))
        let barWidth = max(1.0, slotStep * 0.68)

        for (idx, entry) in summary.normalized.enumerated() {
            guard let val = entry else {
                continue
            }
            let visualIdx = group.rightToLeft ? (count - 1 - idx) : idx
            let barX = box.x + Double(visualIdx) * slotStep + (slotStep - barWidth) * 0.5
            let valY = box.y + box.h - ((val - minBound) / span) * box.h
            let topY = min(zeroY, valY)
            let rawHeight = abs(valY - zeroY)
            let barH = val == 0.0 ? 0.5 : max(1.0, rawHeight)
            let colorHex = resolveHighlightColor(index: idx, value: val, group: group, summary: summary, forLineMarker: false)
                ?? SparklineXMLCodec.toRGBHex(group.seriesColor)
            let frame = SlideFrame(x: .pt(barX), y: .pt(topY), width: .pt(barWidth), height: .pt(barH))
            out.append(.shape(AutoShape(frame: frame, fill: .solid(.hex(colorHex)))))
        }
    }

    private static func appendStackedSparkline(
        group: SparklineGroup,
        summary: PointSummary,
        box: (x: Double, y: Double, w: Double, h: Double),
        into out: inout [SlideElement]
    ) {
        let midY = box.y + box.h * 0.5
        appendAxisLine(yPos: midY, group: group, box: box, into: &out)

        let count = summary.normalized.count
        let slotStep = box.w / Double(max(count, 1))
        let barWidth = max(1.0, slotStep * 0.68)
        let bandHeight = max(1.5, box.h * 0.42)

        for (idx, entry) in summary.normalized.enumerated() {
            guard let val = entry, abs(val) > 1e-12 else {
                continue
            }
            let visualIdx = group.rightToLeft ? (count - 1 - idx) : idx
            let barX = box.x + Double(visualIdx) * slotStep + (slotStep - barWidth) * 0.5
            let topY = val > 0.0 ? (midY - bandHeight) : midY
            let colorHex = resolveHighlightColor(index: idx, value: val, group: group, summary: summary, forLineMarker: false)
                ?? SparklineXMLCodec.toRGBHex(val < 0.0 ? group.negativeColor : group.seriesColor)
            let frame = SlideFrame(x: .pt(barX), y: .pt(topY), width: .pt(barWidth), height: .pt(bandHeight))
            out.append(.shape(AutoShape(frame: frame, fill: .solid(.hex(colorHex)))))
        }
    }

    private static func resolveHighlightColor(
        index: Int,
        value: Double,
        group: SparklineGroup,
        summary: PointSummary,
        forLineMarker: Bool
    ) -> String? {
        if group.showHighPoint, abs(value - summary.highVal) <= 1e-12 {
            return SparklineXMLCodec.toRGBHex(group.highPointColor)
        }
        if group.showLowPoint, abs(value - summary.lowVal) <= 1e-12 {
            return SparklineXMLCodec.toRGBHex(group.lowPointColor)
        }
        if group.showFirstPoint, summary.firstIdx == index {
            return SparklineXMLCodec.toRGBHex(group.firstPointColor)
        }
        if group.showLastPoint, summary.lastIdx == index {
            return SparklineXMLCodec.toRGBHex(group.lastPointColor)
        }
        if group.showNegativePoints, value < 0.0 {
            return SparklineXMLCodec.toRGBHex(group.negativeColor)
        }
        if forLineMarker, group.showMarkers {
            return SparklineXMLCodec.toRGBHex(group.markersColor)
        }
        return nil
    }
}
