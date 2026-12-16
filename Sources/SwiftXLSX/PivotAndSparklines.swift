import Foundation
import SwiftOfficeCore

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
            case .sum: return "sum"
            case .count: return "count"
            case .countNums: return "countNums"
            case .average: return "average"
            case .max: return "max"
            case .min: return "min"
            case .product: return "product"
            case .stdDev: return "stdDev"
            case .stdDevP: return "stdDevp"
            case .variance: return "var"
            case .varianceP: return "varp"
            }
        }

        /// Parses an ECMA-376 `ST_DataConsolidateFunction` XML attribute token.
        public init?(ooxmlFunctionName: String) {
            switch ooxmlFunctionName {
            case "sum": self = .sum
            case "count": self = .count
            case "countNums": self = .countNums
            case "average": self = .average
            case "max": self = .max
            case "min": self = .min
            case "product": self = .product
            case "stdDev": self = .stdDev
            case "stdDevp", "stdDevP": self = .stdDevP
            case "var", "variance": self = .variance
            case "varp", "varianceP": self = .varianceP
            default: return nil
            }
        }

        /// Default Excel display header prefix for a value field.
        public var defaultHeaderPrefix: String {
            switch self {
            case .sum: return "Sum of "
            case .count: return "Count of "
            case .countNums: return "Count Numbers of "
            case .average: return "Average of "
            case .max: return "Max of "
            case .min: return "Min of "
            case .product: return "Product of "
            case .stdDev: return "StdDev of "
            case .stdDevP: return "StdDevp of "
            case .variance: return "Var of "
            case .varianceP: return "Varp of "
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

enum PivotBucketKey: Sendable, Hashable, Comparable {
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

    func filterToken(uses1904: Bool) -> String {
        switch self {
        case .number(let num):
            return pivotFormatNumber(num)
        case .date(let serial):
            let cell = Cell(.date(pivotSerialToUTCDate(serial, uses1904: uses1904)))
            return SpreadsheetFormat.format(cell, epoch1904: uses1904).text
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
        case .number: return 0
        case .date: return 1
        case .text: return 2
        case .boolean: return 3
        case .error: return 4
        case .blank: return 5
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

func pivotSerialToUTCDate(_ serial: Double, uses1904: Bool) -> Date {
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
    return Date(
        timeIntervalSince1970: Double(daysSince1970) * 86_400.0
            + (fraction * 86_400_000.0).rounded() / 1_000.0
    )
}

struct PivotTuple: Sendable, Hashable, Comparable {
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

struct PivotSnapshot: Sendable {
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

struct PivotMaterializedGrid: Sendable {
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
            throw OfficeError.malformedXML(
                part: "pivotTable",
                reason: "PivotTable '\(pivot.name)' must define at least one ValueField"
            )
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
        guard !pivots.isEmpty else { return }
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
    static func buildSnapshot(
        for pivot: PivotTable,
        in workbook: Workbook
    ) throws(OfficeError) -> PivotSnapshot {
        guard let sourceSheet = workbook.sheets.first(where: { $0.name == pivot.sourceSheetName }) else {
            throw OfficeError.missingRequiredPart(
                "PivotTable source worksheet '\(pivot.sourceSheetName)' not found"
            )
        }
        let uses1904 = workbook.uses1904DateSystem
        let minRow = min(pivot.sourceRange.start.row, pivot.sourceRange.end.row)
        let maxRow = max(pivot.sourceRange.start.row, pivot.sourceRange.end.row)
        let minCol = min(pivot.sourceRange.start.column, pivot.sourceRange.end.column)
        let maxCol = max(pivot.sourceRange.start.column, pivot.sourceRange.end.column)

        let headers = try extractHeaderNames(
            from: sourceSheet,
            row: minRow,
            minCol: minCol,
            maxCol: maxCol,
            uses1904: uses1904
        )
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
            dataRows: (minRow + 1)..<(maxRow + 1),
            columns: minCol...maxCol,
            uses1904: uses1904
        )
        let filteredRecords = filterRecords(
            allRecords,
            filters: pivot.filterFields,
            filterIndices: filterIndices,
            uses1904: uses1904
        )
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

    static func extractHeaderNames(
        from sheet: Worksheet,
        row: Int,
        minCol: Int,
        maxCol: Int,
        uses1904: Bool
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
                    rawName = SpreadsheetFormat.format(cell, epoch1904: uses1904).text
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
            } else if let matched = lookup.first(where: {
                $0.key.caseInsensitiveCompare(fieldName) == .orderedSame
            })?.value {
                indices.append(matched)
            } else {
                throw OfficeError.malformedXML(
                    part: "pivotTable",
                    reason: "Column '\(fieldName)' not found in source range for PivotTable '\(pivotName)'"
                )
            }
        }
        return indices
    }

    private static func extractSourceRecords(
        from sheet: Worksheet,
        dataRows: Range<Int>,
        columns: ClosedRange<Int>,
        uses1904: Bool
    ) throws(OfficeError) -> [[PivotBucketKey]] {
        guard !dataRows.isEmpty else { return [] }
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
        filterIndices: [Int],
        uses1904: Bool
    ) -> [[PivotBucketKey]] {
        guard !filters.isEmpty else { return records }
        return records.filter { record in
            for (idx, filterField) in filters.enumerated() {
                guard let allowed = filterField.selectedValues else { continue }
                let colOffset = filterIndices[idx]
                let token = record[colOffset].filterToken(uses1904: uses1904)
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

    static func ensureWorksheetIndex(named name: String, in workbook: inout Workbook) -> Int {
        if let existing = workbook.sheets.firstIndex(where: { $0.name == name }) {
            return existing
        }
        workbook.sheets.append(Worksheet(name: name))
        return workbook.sheets.count - 1
    }

    static func makeCellAddress(row: Int, column: Int) throws(OfficeError) -> CellAddress {
        do {
            return try CellAddress(row: row, column: column)
        } catch {
            throw OfficeError.malformedXML(part: "pivotTable", reason: "Invalid cell coordinates (\(row), \(column))")
        }
    }

    static func makeCellRange(start: CellAddress, end: CellAddress) throws(OfficeError) -> CellRange {
        do {
            return try CellRange("\(start.description):\(end.description)")
        } catch {
            throw OfficeError.malformedXML(
                part: "pivotTable",
                reason: "Invalid cell range \(start.description):\(end.description)"
            )
        }
    }
}

// MARK: - Pivot Summary Grid Materializer & Aggregator Math

extension PivotTableEngine {
    private struct GridHeaderLayout {
        let originRow: Int
        let originCol: Int
        let labelCols: Int
        let headerRows: Int
        let includeRowGrand: Bool
    }

    static func headerRowCount(for pivot: PivotTable) -> Int {
        if pivot.columnFields.isEmpty {
            return 1
        }
        return pivot.columnFields.count + 1 + (pivot.valueFields.count > 1 ? 1 : 0)
    }

    static func writeSummaryGrid(
        for pivot: PivotTable,
        snapshot: PivotSnapshot,
        uses1904: Bool,
        into sheet: inout Worksheet
    ) throws(OfficeError) -> PivotMaterializedGrid {
        let originRow = pivot.targetOrigin.row
        let originCol = pivot.targetOrigin.column
        let labelColCount = pivot.rowFields.count
        let headerRows = headerRowCount(for: pivot)
        let valueCount = max(pivot.valueFields.count, 1)
        let includeRowGrand = pivot.showRowGrandTotals && !pivot.columnFields.isEmpty
        let includeColGrand = pivot.showColumnGrandTotals && !pivot.rowFields.isEmpty

        try writeGridHeaders(
            pivot: pivot,
            snapshot: snapshot,
            uses1904: uses1904,
            layout: GridHeaderLayout(
                originRow: originRow, originCol: originCol,
                labelCols: labelColCount, headerRows: headerRows, includeRowGrand: includeRowGrand
            ),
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

        var currentRow = originRow + headerRows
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
            try writeColumnGrandTotalRow(
                pivot: pivot,
                snapshot: snapshot,
                colTotalsBuckets: colTotalsBuckets,
                row: currentRow,
                includeRowGrand: includeRowGrand,
                into: &sheet
            )
            currentRow += 1
        }

        let totalDataCols = snapshot.colTuples.count * valueCount + (includeRowGrand ? valueCount : 0)
        let lastRow = max(originRow, currentRow - 1)
        let lastCol = max(originCol, originCol + labelColCount + max(totalDataCols, 1) - 1)
        let endAddr = try makeCellAddress(row: lastRow, column: lastCol)
        let fullRange = try makeCellRange(start: pivot.targetOrigin, end: endAddr)
        return PivotMaterializedGrid(
            range: fullRange,
            firstHeaderRowOffset: pivot.columnFields.isEmpty ? 0 : 1,
            firstDataRowOffset: headerRows,
            firstDataColOffset: labelColCount
        )
    }

    private static func writeColumnGrandTotalRow(
        pivot: PivotTable,
        snapshot: PivotSnapshot,
        colTotalsBuckets: [PivotTuple: [[PivotBucketKey]]],
        row: Int,
        includeRowGrand: Bool,
        into sheet: inout Worksheet
    ) throws(OfficeError) {
        let originCol = pivot.targetOrigin.column
        let labelColCount = pivot.rowFields.count
        let valueCount = max(pivot.valueFields.count, 1)
        let grandLabelAddr = try makeCellAddress(row: row, column: originCol)
        sheet.cells[grandLabelAddr] = Cell(.text("Grand Total"))
        for blankOffset in 1..<max(labelColCount, 1) {
            let blankAddr = try makeCellAddress(row: row, column: originCol + blankOffset)
            sheet.cells[blankAddr] = Cell(.blank)
        }
        var dataCol = originCol + labelColCount
        for cTuple in snapshot.colTuples {
            let colRecords = colTotalsBuckets[cTuple] ?? []
            try writeAggregatedValues(
                records: colRecords,
                pivot: pivot,
                valueFieldIndices: snapshot.valueFieldIndices,
                origin: (row, dataCol),
                into: &sheet
            )
            dataCol += valueCount
        }
        if includeRowGrand {
            try writeAggregatedValues(
                records: snapshot.filteredRecords,
                pivot: pivot,
                valueFieldIndices: snapshot.valueFieldIndices,
                origin: (row, dataCol),
                into: &sheet
            )
        }
    }

    private static func writeGridHeaders(
        pivot: PivotTable,
        snapshot: PivotSnapshot,
        uses1904: Bool,
        layout: GridHeaderLayout,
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

        // Row offset 0 is the Column Labels banner; row offsets 1...columnFields.count hold column item tuples
        let bannerAddr = try makeCellAddress(row: layout.originRow, column: dataCol)
        sheet.cells[bannerAddr] = Cell(.text(pivot.columnFields.joined(separator: " / ")))
        if let firstVal = pivot.valueFields.first, pivot.valueFields.count == 1 && layout.labelCols > 0 {
            let cornerAddr = try makeCellAddress(row: layout.originRow, column: layout.originCol)
            sheet.cells[cornerAddr] = Cell(.text(firstVal.resolvedDisplayName))
        }

        for cTuple in snapshot.colTuples {
            for (level, bucket) in cTuple.items.enumerated() {
                let addr = try makeCellAddress(row: layout.originRow + 1 + level, column: dataCol)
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
            let grandAddr = try makeCellAddress(row: layout.originRow + 1, column: dataCol)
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
            let cellStyle: CellStyle
            if let numFmt = valField.numberFormat, !numFmt.isEmpty {
                cellStyle = CellStyle(numberFormat: numFmt)
            } else {
                cellStyle = CellStyle()
            }
            sheet.cells[addr] = Cell(computed, style: cellStyle)
        }
    }

    static func evaluateAggregation(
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
            guard !numbers.isEmpty else { return .error("#DIV/0!") }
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
        guard values.count >= minRequired else { return .error("#DIV/0!") }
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

    static func computeLayoutBounds(
        for pivot: PivotTable,
        snapshot: PivotSnapshot
    ) throws(OfficeError) -> PivotMaterializedGrid {
        let originRow = pivot.targetOrigin.row
        let originCol = pivot.targetOrigin.column
        let labelColCount = pivot.rowFields.count
        let headerRows = headerRowCount(for: pivot)
        let valueCount = max(pivot.valueFields.count, 1)
        let includeRowGrand = pivot.showRowGrandTotals && !pivot.columnFields.isEmpty
        let includeColGrand = pivot.showColumnGrandTotals && !pivot.rowFields.isEmpty
        let dataRows = snapshot.rowTuples.count + (includeColGrand ? 1 : 0)
        let totalDataCols = snapshot.colTuples.count * valueCount + (includeRowGrand ? valueCount : 0)
        let endRow = max(originRow, originRow + headerRows + dataRows - 1)
        let endCol = max(originCol, originCol + labelColCount + max(totalDataCols, 1) - 1)
        let endAddr = try makeCellAddress(row: endRow, column: endCol)
        let fullRange = try makeCellRange(start: pivot.targetOrigin, end: endAddr)
        return PivotMaterializedGrid(
            range: fullRange,
            firstHeaderRowOffset: pivot.columnFields.isEmpty ? 0 : 1,
            firstDataRowOffset: headerRows,
            firstDataColOffset: labelColCount
        )
    }
}
