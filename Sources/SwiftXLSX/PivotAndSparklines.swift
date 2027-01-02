import Foundation
import SwiftOfficeCore

// MARK: - PivotTable Model

/// A pivot table: groups the rows of a source range and calculates a value for each group. Field names are the texts in
/// the first row of `sourceRange`, ignoring case.
public struct PivotTable: Sendable, Hashable, Codable {
    /// How the values of a group become one number. `countNums` counts numbers only; `stdDevP` and `varianceP` use all
    /// values.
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

        /// Text that Excel puts in front of the field name, such as `Sum of `.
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

    /// One calculated column of a ``PivotTable``.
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

    /// A filter above a ``PivotTable``.
    public struct FilterField: Sendable, Hashable, Codable {
        public var sourceColumn: String
        /// The texts to keep, matching exactly and with case. `nil` keeps all.
        public var selectedValues: Set<String>?

        /// To compare, because upper and lower case do not matter.
        var selectedKeys: Set<String>? { selectedValues.map { Set($0.map { $0.lowercased() }) } }

        public init(sourceColumn: String, selectedValues: Set<String>? = nil) {
            self.sourceColumn = sourceColumn
            self.selectedValues = selectedValues
        }
    }

    /// A table, or a name of the workbook or of one `sheet`.
    struct NamedSource: Sendable, Hashable, Codable {
        var name: String
        var sheet: String?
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
        case showsRowGrandTotals
        case showsColumnGrandTotals
        case styleName
        case namedSource, hiddenAxisItems, subtotalFields
    }

    public var name: String
    /// The sheet with the data. In a file, a table or a defined name can stand for the sheet and the range. Then
    /// `refreshPivotTables()` updates both, until you set one of them.
    public var sourceSheetName: String {
        didSet { if !sourceSheetName.isExactly(oldValue) { namedSource = nil } }
    }
    /// Includes the row with the field names.
    public var sourceRange: CellRange {
        didSet { if sourceRange != oldValue { namedSource = nil } }
    }
    var namedSource: NamedSource?
    // Axis items are exclusions. New values remain visible, unlike a page selection.
    var hiddenAxisItems: [String: Set<String>] = [:]
    /// The fields whose subtotals a file shows. New tables have none.
    var subtotalFields: Set<String> = []
    public var targetSheetName: String
    /// Top-left cell of the result.
    public var targetOrigin: CellAddress
    public var rowFields: [String]
    public var columnFields: [String]
    public var valueFields: [ValueField]
    public var filterFields: [FilterField]
    public var showsRowGrandTotals: Bool
    public var showsColumnGrandTotals: Bool
    /// Name of a built-in pivot style of Excel.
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
        showsRowGrandTotals: Bool = true,
        showsColumnGrandTotals: Bool = true,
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
        self.showsRowGrandTotals = showsRowGrandTotals
        self.showsColumnGrandTotals = showsColumnGrandTotals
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
        self.showsRowGrandTotals = try container.decode(Bool.self, forKey: .showsRowGrandTotals)
        self.showsColumnGrandTotals = try container.decode(Bool.self, forKey: .showsColumnGrandTotals)
        self.styleName = try container.decode(String.self, forKey: .styleName)
        hiddenAxisItems = try container.decodeIfPresent([String: Set<String>].self, forKey: .hiddenAxisItems) ?? [:]
        subtotalFields = try container.decodeIfPresent(Set<String>.self, forKey: .subtotalFields) ?? []
        namedSource = try container.decodeIfPresent(NamedSource.self, forKey: .namedSource)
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
        try container.encode(showsRowGrandTotals, forKey: .showsRowGrandTotals)
        try container.encode(showsColumnGrandTotals, forKey: .showsColumnGrandTotals)
        try container.encode(styleName, forKey: .styleName)
        if !hiddenAxisItems.isEmpty { try container.encode(hiddenAxisItems, forKey: .hiddenAxisItems) }
        if !subtotalFields.isEmpty { try container.encode(subtotalFields, forKey: .subtotalFields) }
        try container.encodeIfPresent(namedSource, forKey: .namedSource)
    }
}

// MARK: - Pivot Grouping and Evaluation Structures

enum PivotBucketKey: Sendable, Hashable, Comparable {
    case number(Double)
    case date(Double)
    case text(String)
    case boolean(Bool)
    case error(ExcelError)
    case blank

    static func from(_ value: CellValue, uses1904: Bool) -> PivotBucketKey {
        switch value {
        case .number(let num):
            return num.isFinite ? .number(num == 0 ? 0 : num) : .error(.num)
        case .date(let date):
            // Excel has no dates outside these years, and shows such a cell as a number.
            let serial = SpreadsheetFormat.serial(date, epoch1904: uses1904)
            return (0..<2_958_466).contains(serial) ? .date(serial) : .number(serial)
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
        case .error(let error):
            return error.rawValue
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
            return leftErr.rawValue < rightErr.rawValue
        default:
            return false
        }
    }
}

func pivotSerialToUTCDate(_ serial: Double, uses1904: Bool) -> Date {
    let wholeDays = clampedInt(floor(serial), min: 0, max: 2_958_465) // December 31, 9999
    let fraction = serial.isFinite ? serial - floor(serial) : 0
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

// MARK: - Pivot Tables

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
package enum PivotTableEngine {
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
    package static func refresh(
        _ pivot: PivotTable, in workbook: inout Workbook, replacing saved: CellRange? = nil, limits: SecurityLimits = .standard
    ) throws {
        guard !pivot.valueFields.isEmpty else {
            throw OfficeError.damaged("PivotTable '\(pivot.name)' must define at least one ValueField", part: "pivotTable")
        }
        let snapshot = try buildSnapshot(for: pivot, in: workbook, limits: limits)
        let range = try computeLayoutBounds(for: pivot, snapshot: snapshot, budget: limits.maxXMLNodeCount).range
        let targetIndex = workbook.sheets.firstIndex { $0.name == pivot.targetSheetName }
        var target = targetIndex.map { workbook.sheets[$0] } ?? Worksheet(name: pivot.targetSheetName)
        if let previous = target.pivotRanges[pivot.targetOrigin] ?? saved {
            let stale = target.cells.keys.filter { previous.contains($0) && !range.contains($0) }
            for address in stale { target[address] = nil }
        }
        try writeSummaryGrid(for: pivot, snapshot: snapshot, uses1904: workbook.uses1904DateSystem, into: &target)
        target.pivotRanges[pivot.targetOrigin] = range
        if let targetIndex { workbook.sheets[targetIndex] = target } else { workbook.sheets.append(target) }
    }

    /// Serializes ECMA-376 PivotCache and PivotTable XML parts and relationships into `package`.
    package static func serializeParts(
        for pivots: [PivotTable],
        workbook: Workbook,
        into package: inout OPCPackage,
        limits: SecurityLimits = .standard
    ) throws(OfficeError) {
        guard !pivots.isEmpty else { return }
        var updated = package
        try PivotXMLPackageWriter.serialize(pivots: pivots, workbook: workbook, into: &updated, limits: limits)
        package = updated
    }

    /// Reads all ECMA-376 PivotTable definitions and linked PivotCaches from `package`.
    package static func readPivots(
        from package: OPCPackage,
        sheets: [Worksheet],
        limits: SecurityLimits = .standard
    ) throws(OfficeError) -> [PivotTable] {
        var issues: [ValidationIssue] = []
        return try PivotXMLPackageReader.readAll(from: package, sheets: sheets, limits: limits, issues: &issues).pivots.map(\.model)
    }
}

extension Worksheet {
    func values(in range: CellRange) -> [CellAddress: CellValue] {
        cells.filter { range.contains($0.key) && $0.value.value != .blank }.mapValues(\.value)
    }
}

// MARK: - Pivot Snapshot Extraction and Statistical Aggregation

extension PivotTableEngine {
    static func buildSnapshot(
        for pivot: PivotTable,
        in workbook: Workbook,
        limits: SecurityLimits = .standard
    ) throws(OfficeError) -> PivotSnapshot {
        guard let sourceSheet = workbook.sheets.first(where: { $0.name == pivot.sourceSheetName }) else {
            throw OfficeError.missingPart(
                "PivotTable source worksheet '\(pivot.sourceSheetName)' not found"
            )
        }
        let uses1904 = workbook.uses1904DateSystem
        let minRow = min(pivot.sourceRange.start.row, pivot.sourceRange.end.row)
        let maxRow = max(pivot.sourceRange.start.row, pivot.sourceRange.end.row)
        let minCol = min(pivot.sourceRange.start.column, pivot.sourceRange.end.column)
        let maxCol = max(pivot.sourceRange.start.column, pivot.sourceRange.end.column)

        // Each populated row becomes a full cache record, including its missing fields.
        let bytes = min(limits.maxEntryUncompressedSize, limits.maxTotalUncompressedSize)
        let budget = min(limits.maxXMLNodeCount, bytes / MemoryLayout<PivotBucketKey>.stride)
        let fields = pivot.rowFields.count + pivot.columnFields.count + pivot.valueFields.count + pivot.filterFields.count
        guard maxCol - minCol + 1 <= budget, fields <= budget else { throw .limitExceeded("PivotTable field limit") }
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
            budget: budget,
            uses1904: uses1904
        )
        guard fields <= budget / max(1, allRecords.count) else { throw .limitExceeded("PivotTable field item limit") }
        var excluded: [Int: Set<String>] = [:]
        for index in rowIndices + colIndices { excluded[index] = pivot.hiddenAxisItems[headers[index]] }
        let filteredRecords = filterRecords(
            allRecords,
            excluded: excluded, filters: pivot.filterFields,
            filterIndices: filterIndices,
            uses1904: uses1904
        )
        let shared = try buildSharedItems(columnCount: headers.count, records: allRecords, budget: budget)

        let rowTuples = collectSortedTuples(from: filteredRecords, fieldIndices: rowIndices)
        let colTuples = collectSortedTuples(from: filteredRecords, fieldIndices: colIndices)

        let snapshot = PivotSnapshot(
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
        _ = try computeLayoutBounds(for: pivot, snapshot: snapshot, budget: budget)
        return snapshot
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
                throw OfficeError.damaged("Column '\(fieldName)' is not in the source range of pivot table '\(pivotName)'", part: nil)
            }
        }
        return indices
    }

    private static func extractSourceRecords(
        from sheet: Worksheet,
        dataRows: Range<Int>,
        columns: ClosedRange<Int>,
        budget: Int,
        uses1904: Bool
    ) throws(OfficeError) -> [[PivotBucketKey]] {
        guard !dataRows.isEmpty else { return [] }
        var records: [[PivotBucketKey]] = []
        let width = columns.count
        let rows: [Int]
        if dataRows.count <= min(sheet.cells.count, budget) / width {
            rows = Array(dataRows)
        } else {
            guard sheet.cells.count <= budget else { throw .limitExceeded("PivotTable source scan limit") }
            var populated = Set<Int>()
            for (address, cell) in sheet.cells
            where dataRows.contains(address.row) && columns.contains(address.column) && cell.value != .blank {
                populated.insert(address.row)
                guard populated.count <= budget / width else { throw .limitExceeded("PivotTable record limit") }
            }
            rows = populated.sorted()
        }
        // Excel takes `Tea` and `TEA` for the same item, refuses a file that has both, and shows the first spelling.
        var spellings = [[String: String]](repeating: [:], count: width)
        for row in rows {
            var rowBuckets: [PivotBucketKey] = []
            rowBuckets.reserveCapacity(width)
            var hasNonBlank = false
            for col in columns {
                let addr = try makeCellAddress(row: row, column: col)
                let cellVal = sheet.cells[addr]?.value ?? .blank
                if cellVal != .blank {
                    hasNonBlank = true
                }
                var bucket = PivotBucketKey.from(cellVal, uses1904: uses1904)
                if case .text(let text) = bucket {
                    let column = rowBuckets.count, key = text.lowercased()
                    if let first = spellings[column][key] { bucket = .text(first) } else { spellings[column][key] = text }
                }
                rowBuckets.append(bucket)
            }
            if hasNonBlank {
                records.append(rowBuckets)
            }
        }
        return records
    }

    private static func filterRecords(
        _ records: [[PivotBucketKey]],
        excluded: [Int: Set<String>], filters: [PivotTable.FilterField],
        filterIndices: [Int],
        uses1904: Bool
    ) -> [[PivotBucketKey]] {
        let filters = zip(filterIndices, filters).compactMap { index, filter in filter.selectedKeys.map { (index, $0) } }
        guard !filters.isEmpty || !excluded.isEmpty else { return records }
        return records.filter { record in
            excluded.allSatisfy { !$1.contains(record[$0].filterToken(uses1904: uses1904).lowercased()) }
                && filters.allSatisfy { $1.contains(record[$0].filterToken(uses1904: uses1904).lowercased()) }
        }
    }

    private static func buildSharedItems(
        columnCount: Int,
        records: [[PivotBucketKey]],
        budget: Int
    ) throws(OfficeError) -> (items: [[PivotBucketKey]], maps: [[PivotBucketKey: Int]]) {
        var remaining = budget
        var allItems: [[PivotBucketKey]] = []
        var allMaps: [[PivotBucketKey: Int]] = []
        allItems.reserveCapacity(columnCount)
        allMaps.reserveCapacity(columnCount)

        for colIdx in 0..<columnCount {
            var distinctSet: Set<PivotBucketKey> = []
            for record in records where distinctSet.insert(record[colIdx]).inserted {
                guard remaining > 0 else { throw .limitExceeded("PivotTable shared item limit") }
                remaining -= 1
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

    static func makeCellAddress(row: Int, column: Int) throws(OfficeError) -> CellAddress {
        do {
            return try CellAddress(row: row, column: column)
        } catch {
            throw OfficeError.damaged("Invalid cell coordinates (\(row), \(column))", part: "pivotTable")
        }
    }

    static func makeCellRange(start: CellAddress, end: CellAddress) throws(OfficeError) -> CellRange {
        do {
            return try CellRange("\(start.description):\(end.description)")
        } catch {
            throw OfficeError.damaged("Invalid cell range \(start.description):\(end.description)", part: "pivotTable")
        }
    }
}

// MARK: - Pivot Summary Grid Materializer and Aggregator Math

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

    private static func writeSummaryGrid(
        for pivot: PivotTable,
        snapshot: PivotSnapshot,
        uses1904: Bool,
        into sheet: inout Worksheet
    ) throws(OfficeError) {
        let originRow = pivot.targetOrigin.row
        let originCol = pivot.targetOrigin.column
        let labelColCount = pivot.rowFields.count
        let headerRows = headerRowCount(for: pivot)
        let valueCount = max(pivot.valueFields.count, 1)
        let includeRowGrand = pivot.showsRowGrandTotals && !pivot.columnFields.isEmpty
        let includeColGrand = pivot.showsColumnGrandTotals && !pivot.rowFields.isEmpty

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
        }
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
        var firstError: ExcelError?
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
            case .error(let code):
                if firstError == nil { firstError = code }
            default:
                break
            }
        }
        // Excel shows a source error in every value aggregation except Count / Count Numbers.
        if let firstError, aggregation != .count, aggregation != .countNums { return .error(firstError) }

        switch aggregation {
        case .sum:
            return numbers.isEmpty ? .number(0) : .number(numbers.reduce(0.0, +))
        case .count:
            return .number(Double(nonBlankCount))
        case .countNums:
            return .number(Double(numbers.count))
        case .average:
            guard !numbers.isEmpty else { return .error(.div0) }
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
        guard values.count >= minRequired else { return .error(.div0) }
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
        snapshot: PivotSnapshot,
        budget: Int = SecurityLimits.standard.maxXMLNodeCount
    ) throws(OfficeError) -> PivotMaterializedGrid {
        let originRow = pivot.targetOrigin.row
        let originCol = pivot.targetOrigin.column
        let labelColCount = pivot.rowFields.count
        let headerRows = headerRowCount(for: pivot)
        let valueCount = max(pivot.valueFields.count, 1)
        let includeRowGrand = pivot.showsRowGrandTotals && !pivot.columnFields.isEmpty
        let includeColGrand = pivot.showsColumnGrandTotals && !pivot.rowFields.isEmpty
        let dataRows = snapshot.rowTuples.count + (includeColGrand ? 1 : 0)
        let groups = snapshot.colTuples.count + (includeRowGrand ? 1 : 0)
        let allowedColumns = budget / (headerRows + dataRows) - labelColCount
        guard allowedColumns >= 1, groups <= allowedColumns / valueCount else {
            throw .limitExceeded("PivotTable result grid limit")
        }
        let totalDataCols = groups * valueCount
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
