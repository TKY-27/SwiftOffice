import Foundation
import SwiftOfficeCore
import SwiftOfficeRender

public struct Cell: Sendable, Hashable, Codable, ExpressibleByStringLiteral, ExpressibleByIntegerLiteral,
                    ExpressibleByFloatLiteral, ExpressibleByBooleanLiteral {
    /// For a formula, the last cached or evaluated result, or `.blank` when not yet evaluated.
    public var value: CellValue
    public var style: CellStyle
    /// Excel's invariant expression, without the leading equals sign. Call `workbook.recalculate()` to evaluate.
    public var formula: String?
    /// Optional hyperlink target (external URL or internal `'Sheet1'!A1` location).
    public var hyperlink: String?
    /// Optional Japanese phonetic furigana reading (`<rPh>` in SpreadsheetML, returned by `PHONETIC`).
    public var phoneticText: String?
    /// True when this cell's value was populated by an upstream dynamic-array spill rather than authored directly.
    public internal(set) var isSpilledValue: Bool = false
    /// Multi-cell target range when this cell is the anchor of an evaluated dynamic-array spill.
    package var spillTargetRange: CellRange?
    /// Target range when this cell was read from a legacy CSE `<f t="array" ref="..."/>` without `XLDAPR` metadata.
    package var legacyArrayRange: CellRange?
    /// Original rich-text `<si>` element (`<r><rPr>...`) preserved across round-trips and `Workbook.replaceText`.
    package var richTextSI: SwiftOfficeCore.XMLElement?

    enum CodingKeys: String, CodingKey {
        case value, style, formula, hyperlink, phoneticText
    }

    public init(
        _ value: CellValue = .blank,
        style: CellStyle = .init(),
        formula: String? = nil,
        hyperlink: String? = nil,
        phoneticText: String? = nil
    ) {
        self.value = value
        self.style = style
        self.formula = formula.map { $0.hasPrefix("=") ? String($0.dropFirst()) : $0 }
        self.hyperlink = hyperlink
        self.phoneticText = phoneticText
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.value = try container.decode(CellValue.self, forKey: .value)
        self.style = try container.decode(CellStyle.self, forKey: .style)
        self.formula = try container.decodeIfPresent(String.self, forKey: .formula)
        self.hyperlink = try container.decodeIfPresent(String.self, forKey: .hyperlink)
        self.phoneticText = try container.decodeIfPresent(String.self, forKey: .phoneticText)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(value, forKey: .value)
        try container.encode(style, forKey: .style)
        try container.encodeIfPresent(formula, forKey: .formula)
        try container.encodeIfPresent(hyperlink, forKey: .hyperlink)
        try container.encodeIfPresent(phoneticText, forKey: .phoneticText)
    }

    public init(stringLiteral value: String) { self.init(.text(value)) }
    public init(integerLiteral value: Int) { self.init(.number(Double(value))) }
    public init(floatLiteral value: Double) { self.init(.number(value)) }
    public init(booleanLiteral value: Bool) { self.init(.boolean(value)) }

    public var displayText: String { SpreadsheetFormat.display(self, epoch1904: false) }

    public func displayText(uses1904DateSystem: Bool) -> String {
        SpreadsheetFormat.display(self, epoch1904: uses1904DateSystem)
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.value == rhs.value &&
        lhs.style == rhs.style &&
        lhs.formula == rhs.formula &&
        lhs.hyperlink == rhs.hyperlink &&
        lhs.phoneticText == rhs.phoneticText
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(value)
        hasher.combine(style)
        hasher.combine(formula)
        hasher.combine(hyperlink)
        hasher.combine(phoneticText)
    }
}

struct PreservedPartRelationship: Sendable {
    let oldId: String
    let type: String
    let resolvedTarget: String
    let isExternal: Bool
}

struct PreservedDrawingAnchor: Sendable {
    let element: SwiftOfficeCore.XMLElement
    let relationships: [PreservedPartRelationship]
}

public struct Worksheet: Sendable, Hashable, Codable, CustomStringConvertible {
    public var name: String
    public var cells: [CellAddress: Cell]
    public var mergedRanges: [CellRange]
    /// One-based column index to Excel character width.
    public var columnWidths: [Int: Double]
    /// One-based row index to height in points.
    public var rowHeights: [Int: Double]
    public var hiddenRows: Set<Int>
    public var hiddenColumns: Set<Int>
    public var isHidden: Bool {
        didSet {
            if !isHidden {
                if rawVisibilityState != nil { rawVisibilityState = nil }
            } else if rawVisibilityState != "hidden" && rawVisibilityState != "veryHidden" {
                rawVisibilityState = "hidden"
            }
        }
    }
    package var rawVisibilityState: String? {
        didSet {
            if let raw = rawVisibilityState, raw != "hidden" && raw != "veryHidden" {
                rawVisibilityState = nil
                return
            }
            let hidden = (rawVisibilityState == "hidden" || rawVisibilityState == "veryHidden")
            if isHidden != hidden { isHidden = hidden }
        }
    }
    /// Sheet-scoped defined names (`name -> formula`).
    public var definedNames: [String: String]
    /// Structured SpreadsheetML tables (`ListObject`s) on this worksheet.
    public var tables: [SpreadsheetTable]
    /// Cell comments/notes keyed by cell address.
    public var comments: [CellAddress: CellComment]
    /// AutoFilter range on this worksheet, if enabled.
    public var autoFilterRange: CellRange?
    /// Frozen row/column pane configuration, if present.
    public var freezePane: WorksheetFreezePane?
    /// Worksheet tab RGB hex color (e.g. `"4472C4"`), if set.
    public var tabColor: String?
    /// Embedded pictures and charts in worksheet drawing order.
    public var drawings: [WorksheetDrawing] = []
    /// Page setup and print margins (`<pageSetup>` & `<pageMargins>`), if configured.
    public var pageSetup: WorksheetPageSetup?
    /// Data validation rules (`<dataValidations>`) on this worksheet.
    public var dataValidations: [DataValidation] = []
    /// Conditional formatting rules (`<conditionalFormatting>`) on this worksheet.
    public var conditionalFormats: [ConditionalFormatRule] = []
    /// In-cell sparkline groups (`<x14:sparklineGroups>`) on this worksheet.
    public var sparklineGroups: [SparklineGroup] = []
    var sourcePath: String?
    var preservedDrawingAnchors: [PreservedDrawingAnchor] = []
    var preservedNonNoteVMLFragments: [String] = []
    var preservedVMLRelationships: [PreservedPartRelationship] = []

    enum CodingKeys: String, CodingKey {
        case name, cells, mergedRanges, columnWidths, rowHeights, hiddenRows, hiddenColumns, isHidden
        case rawVisibilityState
        case definedNames, tables, comments, autoFilterRange, freezePane, tabColor, drawings
        case pageSetup, dataValidations, conditionalFormats, sparklineGroups
    }

    public init(
        name: String,
        rows: [[Cell]] = [],
        definedNames: [String: String] = [:],
        tables: [SpreadsheetTable] = [],
        comments: [CellAddress: CellComment] = [:],
        autoFilterRange: CellRange? = nil,
        freezePane: WorksheetFreezePane? = nil,
        tabColor: String? = nil,
        drawings: [WorksheetDrawing] = [],
        pageSetup: WorksheetPageSetup? = nil,
        dataValidations: [DataValidation] = [],
        conditionalFormats: [ConditionalFormatRule] = [],
        sparklineGroups: [SparklineGroup] = []
    ) {
        self.name = name
        self.cells = [:]
        self.mergedRanges = []
        self.columnWidths = [:]
        self.rowHeights = [:]
        self.hiddenRows = []
        self.hiddenColumns = []
        self.isHidden = false
        self.rawVisibilityState = nil
        self.definedNames = definedNames
        self.tables = tables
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
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.name = try container.decode(String.self, forKey: .name)
        self.cells = try container.decodeIfPresent([CellAddress: Cell].self, forKey: .cells) ?? [:]
        self.mergedRanges = try container.decodeIfPresent([CellRange].self, forKey: .mergedRanges) ?? []
        self.columnWidths = try container.decodeIfPresent([Int: Double].self, forKey: .columnWidths) ?? [:]
        self.rowHeights = try container.decodeIfPresent([Int: Double].self, forKey: .rowHeights) ?? [:]
        self.hiddenRows = try container.decodeIfPresent(Set<Int>.self, forKey: .hiddenRows) ?? []
        self.hiddenColumns = try container.decodeIfPresent(Set<Int>.self, forKey: .hiddenColumns) ?? []
        let decodedHidden = try container.decodeIfPresent(Bool.self, forKey: .isHidden) ?? false
        let decodedVis = try container.decodeIfPresent(String.self, forKey: .rawVisibilityState)
        if decodedVis == "hidden" || decodedVis == "veryHidden" {
            self.isHidden = true
            self.rawVisibilityState = decodedVis
        } else {
            self.isHidden = decodedHidden
            self.rawVisibilityState = decodedHidden ? "hidden" : nil
        }
        self.definedNames = try container.decodeIfPresent([String: String].self, forKey: .definedNames) ?? [:]
        self.tables = try container.decodeIfPresent([SpreadsheetTable].self, forKey: .tables) ?? []
        self.comments = try container.decodeIfPresent([CellAddress: CellComment].self, forKey: .comments) ?? [:]
        self.autoFilterRange = try container.decodeIfPresent(CellRange.self, forKey: .autoFilterRange)
        self.freezePane = try container.decodeIfPresent(WorksheetFreezePane.self, forKey: .freezePane)
        self.tabColor = try container.decodeIfPresent(String.self, forKey: .tabColor)
        self.drawings = try container.decodeIfPresent([WorksheetDrawing].self, forKey: .drawings) ?? []
        self.pageSetup = try container.decodeIfPresent(WorksheetPageSetup.self, forKey: .pageSetup)
        self.dataValidations = try container.decodeIfPresent([DataValidation].self, forKey: .dataValidations) ?? []
        self.conditionalFormats = try container.decodeIfPresent([ConditionalFormatRule].self, forKey: .conditionalFormats) ?? []
        self.sparklineGroups = try container.decodeIfPresent([SparklineGroup].self, forKey: .sparklineGroups) ?? []
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(name, forKey: .name)
        try container.encode(cells, forKey: .cells)
        try container.encode(mergedRanges, forKey: .mergedRanges)
        try container.encode(columnWidths, forKey: .columnWidths)
        try container.encode(rowHeights, forKey: .rowHeights)
        try container.encode(hiddenRows, forKey: .hiddenRows)
        try container.encode(hiddenColumns, forKey: .hiddenColumns)
        try container.encode(isHidden, forKey: .isHidden)
        if let rawVisibilityState { try container.encode(rawVisibilityState, forKey: .rawVisibilityState) }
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
    }

    public var description: String {
        "Worksheet(\"\(name)\", cells: \(cells.count))"
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.name == rhs.name &&
        lhs.cells == rhs.cells &&
        lhs.mergedRanges == rhs.mergedRanges &&
        lhs.columnWidths == rhs.columnWidths &&
        lhs.rowHeights == rhs.rowHeights &&
        lhs.hiddenRows == rhs.hiddenRows &&
        lhs.hiddenColumns == rhs.hiddenColumns &&
        lhs.isHidden == rhs.isHidden &&
        lhs.rawVisibilityState == rhs.rawVisibilityState &&
        lhs.definedNames == rhs.definedNames &&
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

    public func hash(into hasher: inout Hasher) {
        hasher.combine(name)
        hasher.combine(cells)
        hasher.combine(mergedRanges)
        hasher.combine(columnWidths)
        hasher.combine(rowHeights)
        hasher.combine(hiddenRows)
        hasher.combine(hiddenColumns)
        hasher.combine(isHidden)
        hasher.combine(rawVisibilityState)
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

    public subscript(_ address: CellAddress) -> Cell? {
        get { cells[address] }
        set { cells[address] = newValue }
    }

    /// One-based coordinates. Use CellAddress for validation of user input.
    public subscript(_ row: Int, _ column: Int) -> Cell? {
        get {
            guard (1...CellAddress.maxRow).contains(row),
                  (1...CellAddress.maxColumn).contains(column) else { return nil }
            return cells[CellAddress(uncheckedRow: row, column: column)]
        }
        set {
            precondition((1...CellAddress.maxRow).contains(row) && (1...CellAddress.maxColumn).contains(column),
                         "Cell indices must be within the Excel grid")
            cells[CellAddress(uncheckedRow: row, column: column)] = newValue
        }
    }

    /// Convenience A1 cell subscript (`sheet["B2"]`); invalid references return `nil` on get and no-op on set.
    public subscript(_ reference: String) -> Cell? {
        get {
            guard let addr = try? CellAddress(reference) else { return nil }
            return cells[addr]
        }
        set {
            guard let addr = try? CellAddress(reference) else { return }
            cells[addr] = newValue
        }
    }

    public mutating func set(_ cell: Cell?, at reference: String) throws {
        cells[try CellAddress(reference)] = cell
    }

    public func cell(at reference: String) throws -> Cell? {
        cells[try CellAddress(reference)]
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

    /// Appends a row of cells immediately after the last populated row (or at row 1 when empty).
    @discardableResult
    public mutating func appendRow(_ row: [Cell]) -> Int {
        var maxRow = 0
        for addr in cells.keys where addr.row > maxRow {
            maxRow = addr.row
        }
        let targetRow = min(maxRow + 1, CellAddress.maxRow)
        for (idx, cell) in row.enumerated() where idx < CellAddress.maxColumn {
            cells[CellAddress(uncheckedRow: targetRow, column: idx + 1)] = cell
        }
        return targetRow
    }

    /// Formats the cell at `address` using this worksheet's date epoch (`epoch1904`).
    public func displayText(at address: CellAddress, epoch1904: Bool = false) -> String {
        guard let cell = cells[address] else { return "" }
        return SpreadsheetFormat.display(cell, epoch1904: epoch1904)
    }

    public func displayText(at reference: String, epoch1904: Bool = false) throws -> String {
        displayText(at: try CellAddress(reference), epoch1904: epoch1904)
    }

    public mutating func addPicture(
        _ image: ImageAsset,
        from: CellAddress,
        fromOffset: SlidePoint = .zero,
        size: SlideSize,
        name: String? = nil,
        altText: String? = nil,
        crop: ImageCrop = .none
    ) {
        drawings.append(WorksheetDrawing(
            from: from,
            fromOffset: fromOffset,
            size: size,
            name: name,
            altText: altText,
            crop: crop,
            content: .picture(image),
            isAuthored: true
        ))
    }

    public mutating func addChart(
        _ chart: SlideChart,
        from: CellAddress,
        fromOffset: SlidePoint = .zero,
        size: SlideSize,
        name: String? = nil,
        altText: String? = nil
    ) {
        drawings.append(WorksheetDrawing(
            from: from,
            fromOffset: fromOffset,
            size: size,
            name: name,
            altText: altText,
            content: .chart(chart),
            isAuthored: true
        ))
    }
}

public struct Workbook: Sendable, Hashable, Codable, CustomStringConvertible {
    public var sheets: [Worksheet]
    public var uses1904DateSystem: Bool
    public var definedNames: [String: String]
    public var properties: DocumentProperties
    public var variant: OfficePackageVariant
    public var pivotTables: [PivotTable]
    var source: SpreadsheetSource?
    package var forcePivotPartRebuild: Bool = false

    enum CodingKeys: String, CodingKey {
        case sheets, uses1904DateSystem, definedNames, properties, variant, pivotTables
    }

    public init(
        sheets: [Worksheet] = [Worksheet(name: "Sheet1")],
        uses1904DateSystem: Bool = false,
        definedNames: [String: String] = [:],
        properties: DocumentProperties = .init(),
        variant: OfficePackageVariant = .xlsx,
        pivotTables: [PivotTable] = []
    ) {
        self.sheets = sheets
        self.uses1904DateSystem = uses1904DateSystem
        self.definedNames = definedNames
        self.properties = properties
        self.variant = variant.baseFormat == .xlsx ? variant : .xlsx
        self.pivotTables = pivotTables
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.sheets = try container.decode([Worksheet].self, forKey: .sheets)
        self.uses1904DateSystem = try container.decodeIfPresent(Bool.self, forKey: .uses1904DateSystem) ?? false
        self.definedNames = try container.decodeIfPresent([String: String].self, forKey: .definedNames) ?? [:]
        self.properties = try container.decodeIfPresent(DocumentProperties.self, forKey: .properties) ?? .init()
        let decodedVariant = try container.decodeIfPresent(OfficePackageVariant.self, forKey: .variant) ?? .xlsx
        self.variant = decodedVariant.baseFormat == .xlsx ? decodedVariant : .xlsx
        self.pivotTables = try container.decodeIfPresent([PivotTable].self, forKey: .pivotTables) ?? []
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(sheets, forKey: .sheets)
        try container.encode(uses1904DateSystem, forKey: .uses1904DateSystem)
        if !definedNames.isEmpty { try container.encode(definedNames, forKey: .definedNames) }
        if !properties.isEmpty { try container.encode(properties, forKey: .properties) }
        if variant != .xlsx { try container.encode(variant, forKey: .variant) }
        if !pivotTables.isEmpty { try container.encode(pivotTables, forKey: .pivotTables) }
    }

    /// Evaluates and writes live aggregated summary grids for all configured `pivotTables`.
    public mutating func refreshPivotTables() throws {
        for pivot in pivotTables {
            try PivotTableEngine.refresh(pivot, in: &self)
        }
    }

    public init(
        contentsOf url: URL,
        limits: SecurityLimits = .standard,
        allowMacroAndTemplateVariants: Bool = false
    ) throws {
        try self.init(
            data: limits.readLocalFile(url),
            limits: limits,
            allowMacroAndTemplateVariants: allowMacroAndTemplateVariants
        )
    }

    public func write(to url: URL) throws {
        guard url.isFileURL else { throw OfficeError.ioError("Expected a local workbook URL") }
        let payload = try data()
        try SharedAtomicFileWriter.write(payload, to: url)
    }

    public var description: String {
        "Workbook(variant: \(variant.rawValue), sheets: \(sheets.count))"
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.sheets == rhs.sheets &&
        lhs.uses1904DateSystem == rhs.uses1904DateSystem &&
        lhs.definedNames == rhs.definedNames &&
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

    /// Case-insensitive worksheet lookup and replacement by sheet name.
    public subscript(sheet name: String) -> Worksheet? {
        get {
            sheets.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }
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

    /// Formats a cell using this workbook's `uses1904DateSystem` setting.
    public func displayText(sheet sheetIndex: Int = 0, at address: CellAddress) -> String {
        guard sheets.indices.contains(sheetIndex) else { return "" }
        return sheets[sheetIndex].displayText(at: address, epoch1904: uses1904DateSystem)
    }

    public func displayText(sheet sheetName: String, at reference: String) throws -> String {
        guard let target = self[sheet: sheetName] else {
            throw SpreadsheetError.invalidSheetName(sheetName)
        }
        return try target.displayText(at: reference, epoch1904: uses1904DateSystem)
    }

    @discardableResult
    public mutating func replaceText(_ target: String, with replacement: String) -> Int {
        guard !target.isEmpty else { return 0 }
        return replaceText([target: replacement])
    }

    /// Simultaneously replaces multiple placeholder tokens across all text cells and comments without cascading.
    @discardableResult
    public mutating func replaceText(_ replacements: [String: String]) -> Int {
        let plan = TemplateReplacementPlan(replacements)
        guard !plan.isEmpty else { return 0 }
        var count = 0
        for sIdx in sheets.indices {
            for (addr, var cell) in sheets[sIdx].cells {
                if case .text(let current) = cell.value {
                    let applied = plan.apply(to: current)
                    if applied.count > 0 {
                        count += applied.count
                        cell.value = .text(applied.result)
                        if let richSI = cell.richTextSI {
                            cell.richTextSI = Self.replaceInRichTextSI(richSI, replacements: replacements)
                        }
                        sheets[sIdx].cells[addr] = cell
                    }
                }
            }
            for (addr, var comment) in sheets[sIdx].comments {
                let applied = plan.apply(to: comment.text)
                if applied.count > 0 {
                    count += applied.count
                    comment.text = applied.result
                    sheets[sIdx].comments[addr] = comment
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

// MARK: - PivotTable CDR Pre-Capture & Post-Sanitization Reconciliation

package struct PreSanitizePivotFootprint: Sendable {
    package let targetSheetName: String
    package let range: CellRange
}

package struct PreSanitizePivotMetadata: Sendable {
    package let headerRowHidden: Bool
    package let hiddenFieldNamesLower: Set<String>
    package let hadMaterializedCells: Bool
}

package struct PreSanitizePivotState: Sendable {
    package let footprints: [PreSanitizePivotFootprint]
    package let metadataByIndex: [Int: PreSanitizePivotMetadata]
}

extension PivotTableEngine {
    package static func capturePreSanitizeState(in workbook: Workbook) -> PreSanitizePivotState {
        var footprints = capturePackagePivotFootprints(in: workbook)
        var metadataByIndex: [Int: PreSanitizePivotMetadata] = [:]

        for (idx, pivot) in workbook.pivotTables.enumerated() {
            let computed = (try? buildSnapshot(for: pivot, in: workbook)).flatMap {
                try? computeLayoutBounds(for: pivot, snapshot: $0).range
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
        stripHidden: Bool
    ) -> Int {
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
                if !meta.hiddenFieldNamesLower.isEmpty {
                    let hidden = meta.hiddenFieldNamesLower
                    pivot.rowFields.removeAll { hidden.contains($0.lowercased()) }
                    pivot.columnFields.removeAll { hidden.contains($0.lowercased()) }
                    pivot.filterFields.removeAll { hidden.contains($0.sourceColumn.lowercased()) }
                    pivot.valueFields.removeAll { hidden.contains($0.sourceColumn.lowercased()) }
                }
            }
            guard !pivot.valueFields.isEmpty,
                  (try? buildSnapshot(for: pivot, in: workbook)) != nil else {
                removedCount += 1
                continue
            }
            survivingPivots.append(pivot)
            materializeFlags.append(meta?.hadMaterializedCells ?? false)
        }
        workbook.pivotTables = survivingPivots

        wipeMaterializedPivotFootprints(preState.footprints, in: &workbook)
        for (idx, pivot) in workbook.pivotTables.enumerated() where materializeFlags[idx] {
            try? refresh(pivot, in: &workbook)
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
                hiddenFieldNamesLower: [],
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
        return PreSanitizePivotMetadata(
            headerRowHidden: headerRowHidden,
            hiddenFieldNamesLower: hiddenFields,
            hadMaterializedCells: hadMaterializedCells
        )
    }

    private static func capturePackagePivotFootprints(in workbook: Workbook) -> [PreSanitizePivotFootprint] {
        guard let src = workbook.source else { return [] }
        var results: [PreSanitizePivotFootprint] = []
        for (partPath, origSheet) in src.originals {
            let sheetName = workbook.sheets.first(where: { $0.sourcePath == partPath })?.name ?? origSheet.name
            for rel in src.package.relationships(for: partPath)
            where !rel.isExternal && rel.type.hasSuffix("/pivotTable") {
                let pivotPart = OPCPackage.resolveTarget(rel.target, relativeTo: partPath)
                guard let root = try? src.package.xmlPart(pivotPart, limits: src.limits)?.root else { continue }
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
