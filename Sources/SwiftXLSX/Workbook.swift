import Foundation
import SwiftOfficeCore
import SwiftOfficeRender

/// One sheet of a workbook: cells, column widths, tables, drawings and print settings. Rows and columns count from 1,
/// as in Excel. `==` ignores content that is only kept for saving, such as shapes.
public struct Worksheet: Sendable, Hashable, Codable, CustomStringConvertible {
    /// 1 to 31 characters (UTF-16), without `[ ] : * ? / \` and without `'` at the ends. Unique in the workbook,
    /// ignoring case. Excel reserves `History`. Saving throws `OfficeError.invalidContent` for invalid names.
    /// Renaming a sheet in a workbook updates sheet references. Text inside formula strings, including
    /// the argument to INDIRECT, stays literal.
    public var name: String {
        didSet {
            if !name.isExactly(oldValue), previousName == nil { previousName = oldValue }
        }
    }
    var previousName: String?
    /// The cells that have content or a style. Other addresses are missing.
    public var cells: [CellAddress: Cell] {
        get { cellStorage }
        // `_modify` yields the storage in place; a `didSet` would copy the whole dictionary per subscript write.
        _modify {
            cachedMaxRow = nil
            let before = headerValues()
            yield &cellStorage
            recordHeaderEdits(before)
        }
        set {
            cachedMaxRow = nil
            let before = headerValues()
            cellStorage = newValue
            recordHeaderEdits(before)
        }
    }
    private var cellStorage: [CellAddress: Cell]
    /// Highest populated row as left by `appendRow`, so consecutive appends skip the O(N) key scan.
    private var cachedMaxRow: Int?
    /// Only the top-left cell of a range is shown. Ranges must not overlap.
    public var mergedRanges: [CellRange]
    /// Widths by column number, 0 to 255: digits of the default font, including the padding. 20 shows as 19.29 in
    /// Excel.
    public var columnWidths: [Int: Double]
    /// Heights by row number, in points: 0 to 409.5.
    public var rowHeights: [Int: Double]
    public var hiddenRows: Set<Int>
    package var filteredRows: Set<Int> = []
    public var hiddenColumns: Set<Int>
    /// Whether the tab is shown. At least one tab of a workbook must be visible.
    public var visibility = WorksheetVisibility.visible
    /// `true` hides the tab as Hide does in Excel. See `visibility` for the stronger kind.
    public var isHidden: Bool {
        get { visibility != .visible }
        set { if newValue != isHidden { visibility = newValue ? .hidden : .visible } }
    }
    /// Names that are valid on this sheet only. The values are formulas, with or without `=`, such as `Data!$A$1:$A$9`.
    public var definedNames: [String: String]
    /// `definedName` of hidden names, print areas and print titles, which a copy of the sheet takes along.
    package var keptNames: [SwiftOfficeCore.XMLElement] = []
    /// Structured SpreadsheetML tables (`ListObject`s) on this worksheet.
    public var tables: [SpreadsheetTable] {
        didSet {
            if previousTables == nil || previousTables?.isEmpty == true { previousTables = oldValue }
        }
    }
    var previousTables: [SpreadsheetTable]?
    var editedHeaders = Set<CellAddress>()
    /// Notes by cell.
    public var comments: [CellAddress: CellComment]
    /// Shows filter buttons in the first row of this range.
    public var autoFilterRange: CellRange?
    /// Frozen row/column pane configuration, if present.
    public var freezePane: WorksheetFreezePane?
    /// Color of the tab.
    public var tabColor: OfficeColor?
    /// Pictures and charts, from back to front. Add them with `addPicture` and `addChart`.
    /// A range chart resolves its series on save and when drawing pages. Imported charts read the cells
    /// when available and fall back to the cache. Edit the cells to keep the links. Assigning new series
    /// values to `drawings[index].content` makes them literal, which can hide named series in LibreOffice Calc.
    public var drawings: [WorksheetDrawing] = []
    /// Paper, scale and margins for printing. `nil` leaves them to the application.
    public var pageSetup: WorksheetPageSetup?
    /// Print settings read from the file that only the page layout needs.
    @OnHeap var printLayout = WorksheetPrintLayout()
    /// Data validation rules (`<dataValidations>`) on this worksheet.
    public var dataValidations: [DataValidation] = []
    /// Conditional formatting rules (`<conditionalFormatting>`) on this worksheet.
    public var conditionalFormats: [ConditionalFormatRule] = []
    /// In-cell sparkline groups (`<x14:sparklineGroups>`) on this worksheet.
    public var sparklineGroups: [SparklineGroup] = []
    // Large ranges keep a single concrete hyperlink at the anchor, including for sanitization.
    var hyperlinkRanges: [CellAddress: CellRange] = [:]
    var pivotRanges: [CellAddress: CellRange] = [:]
    /// The formula elements of what-if data tables by their first cell. They have attributes, but no text.
    var dataTables: [CellAddress: SwiftOfficeCore.XMLElement] = [:]
    /// What array formulas, spilling formulas and data tables gave last for the cells that they fill.
    var formulaResults: [CellAddress: FormulaResult] = [:]
    /// The part of `home` that this sheet was read from. Ask `SpreadsheetSource.path(of:)` for a sheet of a workbook.
    var sourcePath: String?
    var home: SpreadsheetImport?
    /// A sanitized sheet. Its source still has the conversations until it is saved.
    package var hasNoThreads = false
    var sourceRowsAscending = true
    var sourceStringIndices: [Int] = []
    // Members can precede their shared-formula master in the XML.
    var sourceSharedMasters: [Int: [(CellAddress, String)]] = [:]
    /// Column defaults retained for XLSX export without creating blank cells.
    package var importedColumnStyles: [(ClosedRange<Int>, CellStyle?)] = []
    var preservedDrawingAnchors: [PreservedDrawingAnchor] = []
    var preservedNonNoteVMLFragments: [String] = []
    var preservedVMLRelationships: [PreservedPartRelationship] = []

    enum CodingKeys: String, CodingKey {
        case name, cells, mergedRanges, columnWidths, rowHeights, hiddenRows, hiddenColumns
        case visibility, hyperlinkRanges, filteredRows
        case keptNames, previousName, previousTables, editedHeaders
        case definedNames, tables, comments, autoFilterRange, freezePane, tabColor, drawings
        case pageSetup, dataValidations, conditionalFormats, sparklineGroups, dataTables, formulaResults
    }

    /// `rows` starts at A1. The program stops when it does not fit the Excel grid.
    public init(
        name: String,
        rows: [[Cell]] = [],
        definedNames: [String: String] = [:],
        tables: [SpreadsheetTable] = [],
        comments: [CellAddress: CellComment] = [:],
        autoFilterRange: CellRange? = nil,
        freezePane: WorksheetFreezePane? = nil,
        tabColor: OfficeColor? = nil,
        drawings: [WorksheetDrawing] = [],
        pageSetup: WorksheetPageSetup? = nil,
        dataValidations: [DataValidation] = [],
        conditionalFormats: [ConditionalFormatRule] = [],
        sparklineGroups: [SparklineGroup] = []
    ) {
        self.name = name
        self.cellStorage = [:]
        self.mergedRanges = []
        self.columnWidths = [:]
        self.rowHeights = [:]
        self.hiddenRows = []
        self.hiddenColumns = []
        self.definedNames = definedNames
        self.tables = []
        self.comments = comments
        self.autoFilterRange = autoFilterRange
        self.freezePane = freezePane
        self.tabColor = tabColor
        self.drawings = drawings
        self.pageSetup = pageSetup
        self.dataValidations = dataValidations
        self.conditionalFormats = conditionalFormats
        self.sparklineGroups = sparklineGroups
        for (r, row) in rows.enumerated() {
            for (c, cell) in row.enumerated() {
                self[r + 1, c + 1] = cell
            }
        }
        self.tables = tables
        if !tables.isEmpty { previousTables = [] }
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.name = try container.decode(String.self, forKey: .name)
        self.cellStorage = try container.decodeIfPresent([CellAddress: Cell].self, forKey: .cells) ?? [:]
        self.mergedRanges = try container.decodeIfPresent([CellRange].self, forKey: .mergedRanges) ?? []
        self.columnWidths = try container.decodeIfPresent([Int: Double].self, forKey: .columnWidths) ?? [:]
        self.rowHeights = try container.decodeIfPresent([Int: Double].self, forKey: .rowHeights) ?? [:]
        self.hiddenRows = try container.decodeIfPresent(Set<Int>.self, forKey: .hiddenRows) ?? []
        self.filteredRows = try container.decodeIfPresent(Set<Int>.self, forKey: .filteredRows) ?? []
        hyperlinkRanges = try container.decodeIfPresent([CellAddress: CellRange].self, forKey: .hyperlinkRanges) ?? [:]
        self.hiddenColumns = try container.decodeIfPresent(Set<Int>.self, forKey: .hiddenColumns) ?? []
        self.definedNames = try container.decodeIfPresent([String: String].self, forKey: .definedNames) ?? [:]
        self.tables = try container.decodeIfPresent([SpreadsheetTable].self, forKey: .tables) ?? []
        self.comments = try container.decodeIfPresent([CellAddress: CellComment].self, forKey: .comments) ?? [:]
        self.autoFilterRange = try container.decodeIfPresent(CellRange.self, forKey: .autoFilterRange)
        self.freezePane = try container.decodeIfPresent(WorksheetFreezePane.self, forKey: .freezePane)
        self.tabColor = try container.decodeIfPresent(OfficeColor.self, forKey: .tabColor)
        self.drawings = try container.decodeIfPresent([WorksheetDrawing].self, forKey: .drawings) ?? []
        self.pageSetup = try container.decodeIfPresent(WorksheetPageSetup.self, forKey: .pageSetup)
        self.dataValidations = try container.decodeIfPresent([DataValidation].self, forKey: .dataValidations) ?? []
        self.conditionalFormats = try container.decodeIfPresent([ConditionalFormatRule].self, forKey: .conditionalFormats) ?? []
        self.sparklineGroups = try container.decodeIfPresent([SparklineGroup].self, forKey: .sparklineGroups) ?? []
        self.visibility = try container.decodeIfPresent(WorksheetVisibility.self, forKey: .visibility) ?? .visible
        keptNames = try container.decodeIfPresent([SwiftOfficeCore.XMLElement].self, forKey: .keptNames) ?? []
        dataTables = try container.decodeIfPresent([CellAddress: SwiftOfficeCore.XMLElement].self, forKey: .dataTables) ?? [:]
        if let results = try container.decodeIfPresent([CellAddress: FormulaResult].self, forKey: .formulaResults) {
            formulaResults = results
        } else {
            recordArrayResults()
        }
        previousName = try container.decodeIfPresent(String.self, forKey: .previousName)
        previousTables = try container.decodeIfPresent([SpreadsheetTable].self, forKey: .previousTables) ?? (tables.isEmpty ? nil : [])
        editedHeaders = try container.decodeIfPresent(Set<CellAddress>.self, forKey: .editedHeaders) ?? []
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(name, forKey: .name)
        try container.encode(cells, forKey: .cells)
        if !hyperlinkRanges.isEmpty { try container.encode(hyperlinkRanges, forKey: .hyperlinkRanges) }
        try container.encode(mergedRanges, forKey: .mergedRanges)
        try container.encode(columnWidths, forKey: .columnWidths)
        try container.encode(rowHeights, forKey: .rowHeights)
        try container.encode(hiddenRows.sorted(), forKey: .hiddenRows)
        if !filteredRows.isEmpty { try container.encode(filteredRows.sorted(), forKey: .filteredRows) }
        try container.encode(hiddenColumns.sorted(), forKey: .hiddenColumns)
        try container.encode(visibility, forKey: .visibility)
        try container.encode(drawings, forKey: .drawings)
        if !definedNames.isEmpty { try container.encode(definedNames, forKey: .definedNames) }
        if !tables.isEmpty { try container.encode(tables, forKey: .tables) }
        if !comments.isEmpty { try container.encode(comments, forKey: .comments) }
        if let autoFilterRange { try container.encode(autoFilterRange, forKey: .autoFilterRange) }
        if let freezePane { try container.encode(freezePane, forKey: .freezePane) }
        if let tabColor { try container.encode(tabColor, forKey: .tabColor) }
        if let pageSetup { try container.encode(pageSetup, forKey: .pageSetup) }
        if !dataValidations.isEmpty { try container.encode(dataValidations, forKey: .dataValidations) }
        if !conditionalFormats.isEmpty { try container.encode(conditionalFormats, forKey: .conditionalFormats) }
        if !sparklineGroups.isEmpty { try container.encode(sparklineGroups, forKey: .sparklineGroups) }
        if !dataTables.isEmpty { try container.encode(dataTables, forKey: .dataTables) }
        // Without results, a cell in the range of an array formula has been filled since.
        if !formulaResults.isEmpty || !dataTables.isEmpty || cells.values.contains(where: { $0.legacyArrayRange != nil }) {
            try container.encode(formulaResults, forKey: .formulaResults)
        }
        if !keptNames.isEmpty { try container.encode(keptNames, forKey: .keptNames) }
        // Changes that a workbook has yet to follow, if the sheet is not in one.
        try container.encodeIfPresent(previousName, forKey: .previousName)
        if let previousTables, !previousTables.isEmpty { try container.encode(previousTables, forKey: .previousTables) }
        if !editedHeaders.isEmpty { try container.encode(editedHeaders.sorted(), forKey: .editedHeaders) }
    }

    public var description: String {
        "Worksheet(\"\(name)\", cells: \(cells.count))"
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.name.isExactly(rhs.name) &&
        lhs.cells == rhs.cells &&
        lhs.hyperlinkRanges == rhs.hyperlinkRanges &&
        lhs.mergedRanges == rhs.mergedRanges &&
        lhs.columnWidths == rhs.columnWidths &&
        lhs.rowHeights == rhs.rowHeights &&
        lhs.hiddenRows == rhs.hiddenRows &&
        lhs.hiddenColumns == rhs.hiddenColumns &&
        lhs.visibility == rhs.visibility &&
        lhs.definedNames.isExactly(rhs.definedNames) &&
        lhs.tables == rhs.tables &&
        lhs.comments == rhs.comments &&
        lhs.autoFilterRange == rhs.autoFilterRange &&
        lhs.freezePane == rhs.freezePane &&
        lhs.tabColor == rhs.tabColor &&
        lhs.drawings == rhs.drawings &&
        lhs.pageSetup == rhs.pageSetup &&
        lhs.dataValidations == rhs.dataValidations &&
        lhs.conditionalFormats == rhs.conditionalFormats &&
        lhs.sparklineGroups == rhs.sparklineGroups
    }

    /// Stricter than `==`: also covers content that is kept for saving but is not part of the public model, so a
    /// caller that removed such content, like the sanitizer, never gets the original bytes back.
    func isUnchanged(from original: Worksheet) -> Bool {
        self == original
            && preservedDrawingAnchors == original.preservedDrawingAnchors
            && preservedNonNoteVMLFragments == original.preservedNonNoteVMLFragments
            && preservedVMLRelationships == original.preservedVMLRelationships
            && hasSameConditionalFormats(as: original)
            && drawings.allSatisfy { !$0.isAuthored }
            && drawings.map(\.chartXML) == original.drawings.map(\.chartXML)
            && drawings.map(\.nonVisualProperties) == original.drawings.map(\.nonVisualProperties)
            && cells.allSatisfy { address, cell in cell.isUnchanged(from: original.cells[address]) }
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(name)
        hasher.combine(cells)
        hasher.combine(hyperlinkRanges)
        hasher.combine(mergedRanges)
        hasher.combine(columnWidths)
        hasher.combine(rowHeights)
        hasher.combine(hiddenRows)
        hasher.combine(hiddenColumns)
        hasher.combine(visibility)
        hasher.combine(definedNames)
        hasher.combine(tables)
        hasher.combine(comments)
        hasher.combine(autoFilterRange)
        hasher.combine(freezePane)
        hasher.combine(tabColor)
        hasher.combine(drawings)
        hasher.combine(pageSetup)
        hasher.combine(dataValidations)
        hasher.combine(conditionalFormats)
        hasher.combine(sparklineGroups)
    }

    /// The cell at an address, or `nil` when it is empty. Set `nil` to remove it.
    public subscript(_ address: CellAddress) -> Cell? {
        get {
            let cell = cells[address]
            guard cell?.hyperlink == nil, !hyperlinkRanges.isEmpty,
                  let range = hyperlinkRanges.values.first(where: { $0.contains(address) }),
                  let target = cells[range.start]?.hyperlink else { return cell }
            var linked = cell ?? Cell()
            linked.hyperlink = target
            return linked
        }
        set {
            cachedMaxRow = nil
            if !tables.isEmpty, tables.contains(where: {
                $0.hasHeaderRow && $0.range.normalized.start.row == address.row && $0.range.contains(address)
            }) {
                editedHeaders.insert(address)
            }
            cellStorage[address] = newValue
        }
    }

    /// The cell at a row and column, both counted from 1. Reading outside the Excel grid gives `nil`. Writing there
    /// stops the program: use `set(_:at:)` for positions that users type.
    public subscript(_ row: Int, _ column: Int) -> Cell? {
        get {
            guard (1...CellAddress.maxRow).contains(row),
                  (1...CellAddress.maxColumn).contains(column) else { return nil }
            return self[CellAddress(uncheckedRow: row, column: column)]
        }
        set {
            precondition((1...CellAddress.maxRow).contains(row) && (1...CellAddress.maxColumn).contains(column),
                         "Cell indices must be within the Excel grid")
            self[CellAddress(uncheckedRow: row, column: column)] = newValue
        }
    }

    /// The cell at an A1 reference such as `"B2"`. Reading an invalid reference returns `nil`. Writing to one stops the
    /// program, because the value would be lost: use `set(_:at:)`, which throws, for references that users type.
    public subscript(_ reference: String) -> Cell? {
        get {
            guard let addr = try? CellAddress(reference) else { return nil }
            return self[addr]
        }
        set {
            guard let addr = try? CellAddress(reference) else {
                preconditionFailure("\"\(reference)\" is not a cell of the Excel grid")
            }
            self[addr] = newValue
        }
    }

    /// Writes or removes a cell. Throws `OfficeError.invalidArgument` for text such as `"A0"` or `"XFE1"`.
    public mutating func set(_ cell: Cell?, at reference: String) throws {
        self[try CellAddress(reference)] = cell
    }

    /// Reads a cell. Throws `OfficeError.invalidArgument` when the reference is not a cell of the Excel grid.
    public func cell(at reference: String) throws -> Cell? {
        self[try CellAddress(reference)]
    }

    /// Bounding rectangle of all populated cells and merged ranges, or `nil` when empty.
    public var usedRange: CellRange? {
        var minR = Int.max, maxR = Int.min
        var minC = Int.max, maxC = Int.min
        for addr in cells.keys {
            if addr.row < minR { minR = addr.row }
            if addr.row > maxR { maxR = addr.row }
            if addr.column < minC { minC = addr.column }
            if addr.column > maxC { maxC = addr.column }
        }
        for range in mergedRanges {
            let norm = range.normalized
            if norm.start.row < minR { minR = norm.start.row }
            if norm.end.row > maxR { maxR = norm.end.row }
            if norm.start.column < minC { minC = norm.start.column }
            if norm.end.column > maxC { maxC = norm.end.column }
        }
        guard minR <= maxR, minC <= maxC else { return nil }
        return CellRange(
            uncheckedStart: CellAddress(uncheckedRow: minR, column: minC),
            end: CellAddress(uncheckedRow: maxR, column: maxC)
        )
    }

    /// Rows of the used range, including hidden rows. Missing cells are nil. Rows are built on demand.
    public var rows: some RandomAccessCollection<[Cell?]> {
        let range = usedRange
        let firstRow = range?.start.row ?? 1
        let firstColumn = range?.start.column ?? 1
        let width = range?.columnCount ?? 0
        return (0..<(range?.rowCount ?? 0)).lazy.map { offset in
            (0..<width).map { column in self[firstRow + offset, firstColumn + column] }
        }
    }

    var nextRowIndex: Int { (cachedMaxRow ?? cells.keys.reduce(0) { max($0, $1.row) }) + 1 }

    /// Writes a row below the last one that has cells, starting in column A, and gives its row number. An empty array
    /// writes nothing. The program stops when the row does not fit the Excel grid.
    @discardableResult
    public mutating func appendRow(_ row: [Cell]) -> Int {
        let targetRow = nextRowIndex
        precondition(targetRow <= CellAddress.maxRow && row.count <= CellAddress.maxColumn, "The row does not fit the Excel grid")
        for (idx, cell) in row.enumerated() {
            cells[CellAddress(uncheckedRow: targetRow, column: idx + 1)] = cell
        }
        cachedMaxRow = row.isEmpty ? targetRow - 1 : targetRow // set after the writes, which reset it
        return targetRow
    }

    /// The text that Excel shows for a cell, or `""` for an empty one. A formula without a result gives the formula
    /// itself, such as `=A1+1`. Pass the value of `Workbook.uses1904DateSystem`.
    public func displayText(at address: CellAddress, uses1904DateSystem: Bool) -> String {
        guard let cell = cells[address] else { return "" }
        return SpreadsheetFormat.display(cell, epoch1904: uses1904DateSystem)
    }

    /// Throws `OfficeError.invalidArgument` when the reference is not a cell of the Excel grid.
    public func displayText(at reference: String, uses1904DateSystem: Bool) throws -> String {
        displayText(at: try CellAddress(reference), uses1904DateSystem: uses1904DateSystem)
    }

    /// Places a picture with its top-left corner in the cell `anchor`, moved by `offset`.
    public mutating func addPicture(
        _ image: ImageAsset,
        at anchor: CellAddress,
        offset: OfficePoint = .zero,
        size: OfficeSize,
        name: String? = nil,
        altText: String? = nil,
        crop: ImageCrop = .none
    ) {
        drawings.append(WorksheetDrawing(
            from: anchor,
            fromOffset: offset,
            size: size,
            name: name,
            altText: altText,
            crop: crop,
            content: .picture(image),
            isAuthored: true
        ))
    }

    /// Places a picture at a cell in A1 notation. Throws `OfficeError.invalidArgument` for text such as `"A0"`.
    public mutating func addPicture(
        _ image: ImageAsset,
        at anchor: String,
        offset: OfficePoint = .zero,
        size: OfficeSize,
        name: String? = nil,
        altText: String? = nil,
        crop: ImageCrop = .none
    ) throws {
        addPicture(image, at: try CellAddress(anchor), offset: offset, size: size, name: name, altText: altText, crop: crop)
    }

    /// Places a chart with its top-left corner in the cell `anchor`, moved by `offset`. The chart holds its own
    /// numbers. They do not follow the cells of the sheet.
    public mutating func addChart(
        _ chart: OfficeChart,
        at anchor: CellAddress,
        offset: OfficePoint = .zero,
        size: OfficeSize = .init(width: .pt(360), height: .pt(216)),
        name: String? = nil,
        altText: String? = nil
    ) {
        drawings.append(WorksheetDrawing(
            from: anchor,
            fromOffset: offset,
            size: size,
            name: name,
            altText: altText,
            content: .chart(chart),
            isAuthored: true
        ))
    }

    /// Places a chart at a cell in A1 notation. Throws `OfficeError.invalidArgument` for text such as `"A0"`.
    public mutating func addChart(
        _ chart: OfficeChart,
        at anchor: String,
        offset: OfficePoint = .zero,
        size: OfficeSize = .init(width: .pt(360), height: .pt(216)),
        name: String? = nil,
        altText: String? = nil
    ) throws {
        addChart(chart, at: try CellAddress(anchor), offset: offset, size: size, name: name, altText: altText)
    }
}

/// An Excel workbook.
///
/// Saving an opened file keeps the content that this type has no property for, such as shapes, macros and chart sheets.
/// `==` and JSON cover only the public properties. Nothing is recalculated on its own: call `recalculate()`.
public struct Workbook: Sendable, Hashable, Codable, CustomStringConvertible {
    /// The worksheets in tab order. Chart sheets are kept when saving but are not listed.
    /// A copied sheet follows its own tables. References to other sheets such as `Other!A1`
    /// use this workbook's tabs, even when copied from another file. `validate()` warns about missing tabs.
    public var sheets: [Worksheet] {
        get { sheetStorage }
        set {
            sheetStorage = newValue
            finishSheetEdit()
        }
        // Yield the array directly. A didSet observer copies the cell dictionary on each nested write.
        _modify {
            defer { finishSheetEdit() }
            yield &sheetStorage
        }
    }
    private var sheetStorage: [Worksheet] = []
    // Remember the owners without keeping a second copy of the cells across in-place writes.
    private var sheetOrder: [String] = []

    @inline(__always)
    private mutating func finishSheetEdit() {
        guard sheetOrder.count != sheetStorage.count || sheetStorage.indices.contains(where: {
            sheetStorage[$0].previousName != nil || sheetStorage[$0].previousTables != nil
                || !sheetStorage[$0].editedHeaders.isEmpty || sheetOrder[$0] != sheetStorage[$0].name
        }) else { return }
        let names = sheetStorage.map(\.name)
        if sheetOrder != names {
            if !sheetOrder.isEmpty {
                let reserved = allNames
                SheetRenames.nameCopiedTables(in: &sheetStorage, existing: Set(sheetOrder), names: reserved)
            }
            sheetOrder = names
        }
        let (changes, own) = SheetRenames.take(from: &sheetStorage, epoch1904: uses1904DateSystem)
        guard !changes.isEmpty || !own.isEmpty else { return }
        definedNames = definedNames.mapValues(changes.formula)
        for i in keptNames.indices { _ = changes.patch(&keptNames[i]) }
        pivotTables = pivotTables.map(changes.pivot)
        for i in sheetStorage.indices {
            let scoped = changes.inside(own[i])
            if !scoped.isEmpty { sheetStorage[i].updateSheetReferences(scoped) }
        }
        source?.renameReferences(changes)
    }

    /// Whether dates count from 1904, as in old Mac files, instead of 1900.
    public var uses1904DateSystem: Bool
    /// Compatibility version 2 of Excel, which the file names: text functions count code points, not UTF-16 units.
    var countsCodePoints = false
    /// Names that are valid in the whole workbook. The values are formulas, with or without `=`, such as
    /// `Data!$A$1:$A$9`.
    public var definedNames: [String: String]
    /// `definedName` of hidden names.
    package var keptNames: [SwiftOfficeCore.XMLElement] = []
    public var properties: DocumentProperties
    /// The file type that is written.
    public var variant: OfficePackageVariant
    package var importIssues: [ValidationIssue] = []
    /// Call `refreshPivotTables()` after adding one: saving throws when the target sheet does not exist.
    public var pivotTables: [PivotTable]
    var source: SpreadsheetSource?
    package var forcePivotPartRebuild: Bool = false
    /// Name of the file this workbook was opened from, for headers and footers.
    package var fileName: String?
    /// Look of a workbook that was imported from another format.
    @OnHeap var importedAppearance: WorkbookAppearance?
    package var precisionAsShown = false
    /// How the file asks to calculate formulas that depend on themselves.
    package var iteration: IterativeCalculationOptions?

    enum CodingKeys: String, CodingKey {
        case sheets, uses1904DateSystem, definedNames, properties, variant, pivotTables, precisionAsShown, keptNames, iteration
    }

    /// A new workbook, by default with one empty sheet named `Sheet1`. A `variant` of Word or PowerPoint becomes
    /// `xlsx`.
    public init(
        sheets: [Worksheet] = [Worksheet(name: "Sheet1")],
        uses1904DateSystem: Bool = false,
        definedNames: [String: String] = [:],
        properties: DocumentProperties = .init(),
        variant: OfficePackageVariant = .xlsx,
        pivotTables: [PivotTable] = []
    ) {
        self.sheetStorage = sheets
        sheetOrder = sheets.map(\.name)
        SheetRenames.nameCopiedTables(in: &sheetStorage, existing: [], names: definedNames)
        // Sheets that were renamed before belong together already, but each still has to know its own name.
        for (i, rename) in SheetRenames.take(from: &self.sheetStorage, epoch1904: uses1904DateSystem).own {
            sheetStorage[i].updateSheetReferences(rename)
        }
        self.uses1904DateSystem = uses1904DateSystem
        self.definedNames = definedNames
        self.properties = properties
        self.variant = variant.baseFormat == .spreadsheet ? variant : .xlsx
        self.pivotTables = pivotTables
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.sheetStorage = try container.decode([Worksheet].self, forKey: .sheets)
        precisionAsShown = try container.decodeIfPresent(Bool.self, forKey: .precisionAsShown) ?? false
        iteration = try container.decodeIfPresent(IterativeCalculationOptions.self, forKey: .iteration)
        self.uses1904DateSystem = try container.decodeIfPresent(Bool.self, forKey: .uses1904DateSystem) ?? false
        self.definedNames = try container.decodeIfPresent([String: String].self, forKey: .definedNames) ?? [:]
        keptNames = try container.decodeIfPresent([SwiftOfficeCore.XMLElement].self, forKey: .keptNames) ?? []
        self.properties = try container.decodeIfPresent(DocumentProperties.self, forKey: .properties) ?? .init()
        let decodedVariant = try container.decodeIfPresent(OfficePackageVariant.self, forKey: .variant) ?? .xlsx
        self.variant = decodedVariant.baseFormat == .spreadsheet ? decodedVariant : .xlsx
        self.pivotTables = try container.decodeIfPresent([PivotTable].self, forKey: .pivotTables) ?? []
        finishSheetEdit()
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(sheetsWithCurrentCharts(), forKey: .sheets)
        if precisionAsShown { try container.encode(true, forKey: .precisionAsShown) }
        try container.encodeIfPresent(iteration, forKey: .iteration)
        try container.encode(uses1904DateSystem, forKey: .uses1904DateSystem)
        if !definedNames.isEmpty { try container.encode(definedNames, forKey: .definedNames) }
        if !keptNames.isEmpty { try container.encode(keptNames, forKey: .keptNames) }
        if !properties.isEmpty { try container.encode(properties, forKey: .properties) }
        if variant != .xlsx { try container.encode(variant, forKey: .variant) }
        if !pivotTables.isEmpty { try container.encode(pivotTables, forKey: .pivotTables) }
    }

    /// Calculates all pivot tables and writes the results over the cells of the target sheet, which is created if
    /// missing. Cells outside a shrinking result are cleared. Throws `OfficeError` when a source sheet or column
    /// does not exist, or when a pivot table that needs rebuilding has no value field.
    /// A source that is a table or a defined name is looked up again.
    ///
    /// A pivot table of an opened file keeps everything the file says about it as long as its data and results are the
    /// same. Otherwise it is written anew, with what ``PivotTable`` describes.
    public mutating func refreshPivotTables() throws {
        try refreshPivotTables(limits: .standard)
    }

    /// Refreshes all tables atomically within the supplied resource limits.
    public mutating func refreshPivotTables(limits: SecurityLimits) throws {
        var updated = self
        try updated.refreshAllPivots(limits: limits)
        self = updated
    }

    private mutating func refreshAllPivots(limits: SecurityLimits) throws {
        for position in pivotTables.indices {
            guard let pivot = pivotTables[position].followingSource(in: self) else {
                let (name, source) = (pivotTables[position].name, pivotTables[position].namedSource?.name ?? "")
                throw OfficeError.invalidContent(
                    "The source '\(source)' of the pivot table '\(name)' is not a table or a plain range", code: "XLSX_PIVOT_SOURCE_UNKNOWN"
                )
            }
            pivotTables[position] = pivot
            let index = source?.originalPivots.firstIndex {
                $0.model.targetSheetName == pivot.targetSheetName && $0.model.targetOrigin == pivot.targetOrigin
            }
            let saved = index.flatMap { source?.originalPivots[$0] }
            if let saved, !saved.isStale, saved.model == pivot, hasSavedResults(saved) { continue }

            try PivotTableEngine.refresh(pivot, in: &self, replacing: saved?.resultRange, limits: limits)
            if let index { source?.originalPivots[index].isStale = true }
        }
    }

    private func hasSavedResults(_ saved: ImportedPivot) -> Bool {
        let pivot = saved.model, range = saved.resultRange
        guard let data = self[sheet: pivot.sourceSheetName], let oldData = source?.original(of: data),
              let report = self[sheet: pivot.targetSheetName], let oldReport = source?.original(of: report) else { return false }
        let results = report.values(in: range)
        // An empty report can be intentional when no value field was added.
        guard !results.isEmpty || pivot.valueFields.isEmpty, results == oldReport.values(in: range) else { return false }
        let values = data.values(in: pivot.sourceRange)
        // A named range can have grown before the file was saved, without a refresh.
        if !pivot.valueFields.isEmpty, pivot.namedSource != nil, let recordCount = saved.recordCount,
           Set(values.keys.map(\.row)).subtracting([pivot.sourceRange.start.row]).count > recordCount { return false }
        return values == oldData.values(in: pivot.sourceRange)
    }

    /// Opens a `.xlsx`, `.xlsm`, `.xltx` or `.xltm` file. Use `OfficeDocument` for `.xls`, `.xlsb`, `.ods` and `.csv`.
    /// Throws `OfficeError.passwordRequired` or `.wrongPassword` for a protected file; other files ignore `password`.
    /// Files with macros throw `.macrosNotAllowed` unless `allowMacros` is `true`. Macros are never run.
    public init(
        contentsOf url: URL,
        password: String? = nil,
        limits: SecurityLimits = .standard,
        allowMacros: Bool = false
    ) throws {
        try self.init(
            data: limits.readLocalFile(url),
            password: password,
            limits: limits,
            allowMacros: allowMacros
        )
        fileName = url.lastPathComponent
    }

    /// Saves the workbook to a local file. The folder must exist. A failure leaves an existing file as it was. Throws the
    /// errors of `data(password:)`, and `OfficeError.fileAccess` for the file.
    ///
    /// The extension of `url` decides the type: a template opened from `.xltx` becomes a
    /// workbook in an `.xlsx` file, and types without macros leave them out. An extension that is unknown or missing keeps
    /// `variant`, and one of another format throws `OfficeError.unsupportedConversion`.
    public func write(to url: URL, password: String? = nil) throws {
        guard url.isFileURL else { throw OfficeError.invalidArgument("Expected a local workbook URL") }
        var book = self
        book.variant = try variant.named(by: url)
        let payload = try book.data(password: password)
        try SharedAtomicFileWriter.write(payload, to: url)
    }

    public var description: String {
        "Workbook(variant: \(variant.rawValue), sheets: \(sheets.count))"
    }

    /// See `Worksheet.recordArrayResults()`. Every importer of another format has to call this.
    package mutating func recordArrayResults() {
        for index in sheetStorage.indices { sheetStorage[index].recordArrayResults() }
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.sheets == rhs.sheets &&
        lhs.uses1904DateSystem == rhs.uses1904DateSystem &&
        lhs.definedNames.isExactly(rhs.definedNames) &&
        lhs.properties == rhs.properties &&
        lhs.variant == rhs.variant &&
        lhs.pivotTables == rhs.pivotTables
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(sheets)
        hasher.combine(uses1904DateSystem)
        hasher.combine(definedNames)
        hasher.combine(properties)
        hasher.combine(variant)
        hasher.combine(pivotTables)
    }

    /// The worksheet with this name, ignoring case. Setting a sheet replaces or adds it; setting `nil` removes it.
    public subscript(sheet name: String) -> Worksheet? {
        get {
            sheets.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }
        }
        // In place: a copy of the sheet for each write would make filling it take quadratic time.
        _modify {
            if let idx = sheets.firstIndex(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
                var sheet: Worksheet? = sheets[idx]
                sheets[idx] = Worksheet(name: "")
                defer { if let sheet { sheets[idx] = sheet } else { sheets.remove(at: idx) } }
                yield &sheet
            } else {
                var sheet: Worksheet?
                defer { if let sheet { sheets.append(sheet) } }
                yield &sheet
            }
        }
        set {
            if let idx = sheets.firstIndex(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
                if let newValue {
                    sheets[idx] = newValue
                } else {
                    sheets.remove(at: idx)
                }
            } else if let newValue {
                sheets.append(newValue)
            }
        }
    }

    /// The text that Excel shows for a cell such as `B2`. Throws `OfficeError.invalidArgument` when the worksheet or the
    /// reference does not exist.
    public func displayText(onSheetAt sheetIndex: Int = 0, at reference: String) throws -> String {
        guard sheets.indices.contains(sheetIndex) else { throw OfficeError.sheetOutOfRange(sheetIndex) }
        return try sheets[sheetIndex].displayText(at: reference, uses1904DateSystem: uses1904DateSystem)
    }

    /// The text that Excel shows for a cell such as `B2`. Throws `OfficeError.invalidArgument` when the worksheet or the
    /// reference does not exist.
    public func displayText(onSheetNamed sheetName: String, at reference: String) throws -> String {
        guard let sheet = self[sheet: sheetName] else { throw OfficeError.unknownSheet(sheetName) }
        return try sheet.displayText(at: reference, uses1904DateSystem: uses1904DateSystem)
    }

    /// Replaces text in cells and notes, and gives the number of matches. Changing a table header also
    /// updates structured references. Cells with formulas keep them and their results.
    @discardableResult
    public mutating func replaceText(_ target: String, with replacement: String) -> Int {
        guard !target.isEmpty else { return 0 }
        return replaceText([target: replacement])
    }

    /// Replaces several texts in cells and notes at once, and gives the number of matches. Replaced text is not
    /// searched again.
    @discardableResult
    public mutating func replaceText(_ replacements: [String: String]) -> Int {
        let plan = TemplateReplacementPlan(replacements)
        guard !plan.isEmpty else { return 0 }
        var count = 0
        defer { finishSheetEdit() }
        for sIdx in sheetStorage.indices {
            for (addr, var cell) in sheetStorage[sIdx].cells {
                if let current = sheetStorage[sIdx].editableText(in: cell, at: addr) {
                    let applied = plan.apply(to: current)
                    if applied.count > 0 {
                        count += applied.count
                        cell.value = .text(applied.result)
                        if let richSI = cell.richTextSI {
                            cell.richTextSI = Self.replaceInRichTextSI(richSI, replacements: replacements)
                        }
                        sheetStorage[sIdx][addr] = cell
                    }
                }
            }
            for (addr, var comment) in sheetStorage[sIdx].comments {
                let applied = plan.apply(to: comment.text)
                if applied.count > 0 {
                    count += applied.count
                    comment.text = applied.result
                    sheetStorage[sIdx].comments[addr] = comment
                }
            }
        }
        return count
    }
}

private extension Workbook {
    struct RichRunSlot {
        let childIndex: Int
        let isRun: Bool
        let start: Int
        let end: Int
        let units: [UInt16]
    }

    static func extractRichRunSlots(
        from si: SwiftOfficeCore.XMLElement
    ) -> (slots: [RichRunSlot], full: [UInt16]) {
        var slots: [RichRunSlot] = []
        var full: [UInt16] = []
        for (idx, child) in si.children.enumerated() {
            guard case .element(let el) = child else { continue }
            if el.localName == "r" {
                let raw = el.firstChild(localName: "t")?.textContent ?? ""
                let units = Array(SpreadsheetXML.unescape(raw).utf16)
                slots.append(RichRunSlot(
                    childIndex: idx, isRun: true, start: full.count, end: full.count + units.count, units: units
                ))
                full.append(contentsOf: units)
            } else if el.localName == "t" {
                let units = Array(SpreadsheetXML.unescape(el.textContent).utf16)
                slots.append(RichRunSlot(
                    childIndex: idx, isRun: false, start: full.count, end: full.count + units.count, units: units
                ))
                full.append(contentsOf: units)
            }
        }
        return (slots, full)
    }

    static func replaceInRichTextSI(
        _ si: SwiftOfficeCore.XMLElement,
        replacements: [String: String]
    ) -> SwiftOfficeCore.XMLElement? {
        let pairs: [(key: [UInt16], val: [UInt16])] = replacements
            .filter { !$0.key.isEmpty }
            .sorted {
                $0.key.utf16.count != $1.key.utf16.count
                    ? ($0.key.utf16.count > $1.key.utf16.count)
                    : ($0.key < $1.key)
            }
            .map { (Array($0.key.utf16), Array($0.value.utf16)) }
        guard !pairs.isEmpty else { return si }

        let (slots, full) = extractRichRunSlots(from: si)
        guard !slots.isEmpty else { return nil }

        var matches: [(start: Int, end: Int, rep: [UInt16])] = []
        var pos = 0
        while pos < full.count {
            var hit: (len: Int, rep: [UInt16])?
            for pair in pairs where pos + pair.key.count <= full.count {
                if full[pos..<(pos + pair.key.count)].elementsEqual(pair.key) {
                    hit = (pair.key.count, pair.val)
                    break
                }
            }
            if let hit {
                matches.append((pos, pos + hit.len, hit.rep))
                pos += hit.len
            } else {
                pos += 1
            }
        }
        guard !matches.isEmpty else { return si }

        var rebuilt = Array(repeating: [UInt16](), count: slots.count)
        func slotIndex(for offset: Int) -> Int {
            for (sIdx, slot) in slots.enumerated() where offset < slot.end {
                return sIdx
            }
            return slots.count - 1
        }
        var mIdx = 0
        var cur = 0
        while cur < full.count {
            if mIdx < matches.count && cur == matches[mIdx].start {
                let targetSlot = slotIndex(for: cur)
                rebuilt[targetSlot].append(contentsOf: matches[mIdx].rep)
                cur = matches[mIdx].end
                mIdx += 1
            } else {
                let targetSlot = slotIndex(for: cur)
                rebuilt[targetSlot].append(full[cur])
                cur += 1
            }
        }

        var updated = si
        updated.name = "si"
        for (sIdx, slot) in slots.enumerated() {
            let newStr = String(decoding: rebuilt[sIdx], as: UTF16.self)
            let escaped = SpreadsheetXML.escape(newStr)
            let tAttrs: [(String, String)] = SpreadsheetXML.needsPreserveSpace(newStr)
                ? [("xml:space", "preserve")]
                : []
            let newT = SwiftOfficeCore.XMLElement("t", tAttrs, text: escaped)
            if slot.isRun, case .element(var runEl) = updated.children[slot.childIndex] {
                if let tPos = runEl.children.firstIndex(where: {
                    if case .element(let e) = $0 { return e.localName == "t" }
                    return false
                }) {
                    runEl.children[tPos] = .element(newT)
                } else {
                    runEl.append(newT)
                }
                updated.children[slot.childIndex] = .element(runEl)
            } else {
                updated.children[slot.childIndex] = .element(newT)
            }
        }
        updated.children.removeAll {
            if case .element(let e) = $0 { return e.localName == "rPh" || e.localName == "phoneticPr" }
            return false
        }
        return updated
    }
}

// MARK: - PivotTable Definitions Around Sanitizing

package struct PreSanitizePivotFootprint: Sendable {
    package let targetSheetName: String
    package let range: CellRange
}

package struct PreSanitizePivotMetadata: Sendable {
    package let headerRowHidden: Bool
    package let pivotWithoutHiddenFields: PivotTable
    package let hadMaterializedCells: Bool
}

package struct PreSanitizePivotState: Sendable {
    package let footprints: [PreSanitizePivotFootprint]
    package let metadataByIndex: [Int: PreSanitizePivotMetadata]
}

extension PivotTableEngine {
    private static func validSnapshot(
        for pivot: PivotTable, in workbook: Workbook, limits: SecurityLimits
    ) throws -> PivotSnapshot? {
        do {
            return try buildSnapshot(for: pivot, in: workbook, limits: limits)
        } catch OfficeError.limitExceeded(let reason) {
            throw OfficeError.limitExceeded(reason)
        } catch {
            return nil
        }
    }

    package static func capturePreSanitizeState(in workbook: Workbook, limits: SecurityLimits) throws -> PreSanitizePivotState {
        var footprints = try capturePackagePivotFootprints(in: workbook, limits: limits)
        var metadataByIndex: [Int: PreSanitizePivotMetadata] = [:]

        for (idx, pivot) in workbook.pivotTables.enumerated() {
            let computed = try validSnapshot(for: pivot, in: workbook, limits: limits).flatMap {
                try? computeLayoutBounds(for: pivot, snapshot: $0, budget: limits.maxXMLNodeCount).range
            }
            if let computed {
                footprints.append(PreSanitizePivotFootprint(targetSheetName: pivot.targetSheetName, range: computed))
            }
            let targetSheet = workbook.sheets.first {
                $0.name.caseInsensitiveCompare(pivot.targetSheetName) == .orderedSame
            }
            let candidateRanges: [CellRange] = (computed.map { [$0] } ?? []) + footprints.compactMap { fp in
                guard fp.targetSheetName.caseInsensitiveCompare(pivot.targetSheetName) == .orderedSame,
                      rangeContains(fp.range, pivot.targetOrigin) else { return nil }
                return fp.range
            }
            let hadCells: Bool = {
                guard let targetSheet else { return false }
                if targetSheet.cells[pivot.targetOrigin] != nil { return true }
                return candidateRanges.contains { rng in
                    targetSheet.cells.keys.contains { rangeContains(rng, $0) }
                }
            }()
            metadataByIndex[idx] = buildPreSanitizeMetadata(
                for: pivot,
                in: workbook,
                hadMaterializedCells: hadCells
            )
        }
        return PreSanitizePivotState(footprints: footprints, metadataByIndex: metadataByIndex)
    }

    package static func reconcileAfterSanitize(
        in workbook: inout Workbook,
        preState: PreSanitizePivotState,
        stripHidden: Bool,
        limits: SecurityLimits,
        invalidSource: (PivotTable) -> Bool
    ) throws -> Int {
        let validSheets = Set(workbook.sheets.map { $0.name.lowercased() })
        var survivingPivots: [PivotTable] = []
        var materializeFlags: [Bool] = []
        var removedCount = 0

        for (idx, var pivot) in workbook.pivotTables.enumerated() {
            let meta = preState.metadataByIndex[idx]
            guard validSheets.contains(pivot.sourceSheetName.lowercased()),
                  validSheets.contains(pivot.targetSheetName.lowercased()) else {
                removedCount += 1
                continue
            }
            if stripHidden, let meta {
                if meta.headerRowHidden {
                    removedCount += 1
                    continue
                }
                // Scrubbing a hidden header can already have renamed the live pivot field.
                pivot = meta.pivotWithoutHiddenFields
            }
            guard !pivot.valueFields.isEmpty, !invalidSource(pivot),
                  try validSnapshot(for: pivot, in: workbook, limits: limits) != nil else {
                removedCount += 1
                continue
            }
            survivingPivots.append(pivot)
            materializeFlags.append(meta?.hadMaterializedCells ?? false)
        }
        workbook.pivotTables = survivingPivots

        wipeMaterializedPivotFootprints(preState.footprints, in: &workbook)
        for (idx, pivot) in workbook.pivotTables.enumerated() where materializeFlags[idx] {
            try refresh(pivot, in: &workbook, limits: limits)
        }
        workbook.forcePivotPartRebuild = true
        return removedCount
    }

    private static func wipeMaterializedPivotFootprints(
        _ footprints: [PreSanitizePivotFootprint],
        in workbook: inout Workbook
    ) {
        for fp in footprints {
            guard let sIdx = workbook.sheets.firstIndex(where: {
                $0.name.caseInsensitiveCompare(fp.targetSheetName) == .orderedSame
            }) else { continue }
            let protectedRanges = workbook.pivotTables.compactMap { pivot -> CellRange? in
                guard pivot.sourceSheetName.caseInsensitiveCompare(fp.targetSheetName) == .orderedSame else {
                    return nil
                }
                return pivot.sourceRange.normalized
            }
            for addr in Array(workbook.sheets[sIdx].cells.keys) where rangeContains(fp.range, addr) {
                if protectedRanges.contains(where: { rangeContains($0, addr) }) { continue }
                workbook.sheets[sIdx].cells.removeValue(forKey: addr)
            }
        }
    }

    private static func buildPreSanitizeMetadata(
        for pivot: PivotTable,
        in workbook: Workbook,
        hadMaterializedCells: Bool
    ) -> PreSanitizePivotMetadata {
        guard let sourceSheet = workbook.sheets.first(where: {
            $0.name.caseInsensitiveCompare(pivot.sourceSheetName) == .orderedSame
        }) else {
            return PreSanitizePivotMetadata(
                headerRowHidden: false,
                pivotWithoutHiddenFields: pivot,
                hadMaterializedCells: hadMaterializedCells
            )
        }
        let hiddenRows = sourceSheet.hiddenRows.union(sourceSheet.rowHeights.filter { $0.value <= 0 }.map(\.key))
        let hiddenCols = sourceSheet.hiddenColumns.union(sourceSheet.columnWidths.filter { $0.value <= 0 }.map(\.key))
        let normSrc = pivot.sourceRange.normalized
        let headerRowHidden = hiddenRows.contains(normSrc.start.row)
        let headers = (try? extractHeaderNames(
            from: sourceSheet,
            row: normSrc.start.row,
            minCol: normSrc.start.column,
            maxCol: normSrc.end.column,
            uses1904: workbook.uses1904DateSystem
        )) ?? []
        var firstColByLower: [String: Int] = [:]
        for (offset, title) in headers.enumerated() {
            let lower = title.lowercased()
            if firstColByLower[lower] == nil {
                firstColByLower[lower] = normSrc.start.column + offset
            }
        }
        var hiddenFields = Set<String>()
        for (lower, col) in firstColByLower where hiddenCols.contains(col) {
            hiddenFields.insert(lower)
        }
        var visible = pivot
        if !hiddenFields.isEmpty {
            visible.rowFields.removeAll { hiddenFields.contains($0.lowercased()) }
            visible.columnFields.removeAll { hiddenFields.contains($0.lowercased()) }
            visible.filterFields.removeAll { hiddenFields.contains($0.sourceColumn.lowercased()) }
            visible.valueFields.removeAll { hiddenFields.contains($0.sourceColumn.lowercased()) }
        }
        return PreSanitizePivotMetadata(
            headerRowHidden: headerRowHidden,
            pivotWithoutHiddenFields: visible,
            hadMaterializedCells: hadMaterializedCells
        )
    }

    private static func capturePackagePivotFootprints(
        in workbook: Workbook, limits: SecurityLimits
    ) throws -> [PreSanitizePivotFootprint] {
        guard let src = workbook.source else { return [] }
        var results: [PreSanitizePivotFootprint] = []
        for (partPath, origSheet) in src.originals {
            let sheetName = workbook.sheets.first(where: { src.path(of: $0) == partPath })?.name ?? origSheet.name
            for rel in src.package.relationships(for: partPath)
            where !rel.isExternal && rel.type.hasSuffix("/pivotTable") {
                let pivotPart = OPCPackage.resolveTarget(rel.target, relativeTo: partPath)
                guard let root = try src.package.xmlPart(pivotPart, limits: limits)?.root else { continue }
                var locRange: CellRange?
                var pageCount = 0
                for child in root.elementChildren {
                    if child.localName == "location", let ref = child[attribute: "ref"] {
                        locRange = (try? CellRange(ref))
                            ?? (try? CellAddress(ref)).map { CellRange(uncheckedStart: $0, end: $0) }
                    } else if child.localName == "pageFields" {
                        pageCount = child[attribute: "count"].flatMap(Int.init) ?? child.elementChildren.count
                    }
                }
                if let loc = locRange?.normalized {
                    let topRow = pageCount > 0 ? max(1, loc.start.row - pageCount - 1) : loc.start.row
                    let startAddr = CellAddress(uncheckedRow: topRow, column: loc.start.column)
                    let expanded = CellRange(uncheckedStart: startAddr, end: loc.end)
                    results.append(PreSanitizePivotFootprint(targetSheetName: sheetName, range: expanded))
                }
            }
        }
        return results
    }

    private static func rangeContains(_ range: CellRange, _ addr: CellAddress) -> Bool {
        let norm = range.normalized
        return addr.row >= norm.start.row && addr.row <= norm.end.row
            && addr.column >= norm.start.column && addr.column <= norm.end.column
    }
}

/// Whether the tab of a worksheet is shown.
public enum WorksheetVisibility: String, Sendable, Hashable, Codable, CaseIterable {
    case visible
    /// Users can show the sheet with Unhide in Excel.
    case hidden
    /// Unhide does not offer the sheet. Only a program can show it.
    case veryHidden
}
