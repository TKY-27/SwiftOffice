import Foundation
import SwiftOfficeCore
import SwiftOfficeRender

/// One-based Excel coordinates. Absolute references such as `$AB$3` are accepted.
public struct CellAddress: Hashable, Comparable, Sendable, Codable, CustomStringConvertible {
    public static let maxRow = 1_048_576
    public static let maxColumn = 16_384
    public let row: Int
    public let column: Int

    public init(row: Int, column: Int) throws {
        guard (1...Self.maxRow).contains(row), (1...Self.maxColumn).contains(column) else {
            throw SpreadsheetError.invalidAddress("row \(row), column \(column)")
        }
        self.row = row
        self.column = column
    }

    package init(uncheckedRow row: Int, column: Int) {
        self.row = min(max(row, 1), Self.maxRow)
        self.column = min(max(column, 1), Self.maxColumn)
    }

    public init(_ reference: String) throws {
        var bytes = reference.utf8[...]
        if bytes.first == 36 { bytes.removeFirst() }
        var column = 0
        while let c = bytes.first, (65...90).contains(c) || (97...122).contains(c) {
            column = column * 26 + Int(c & 31)
            guard column <= Self.maxColumn else { throw SpreadsheetError.invalidAddress(reference) }
            bytes.removeFirst()
        }
        if bytes.first == 36 { bytes.removeFirst() }
        guard column > 0, bytes.first != 48, bytes.allSatisfy({ (48...57).contains($0) }),
              let row = Int(String(decoding: bytes, as: UTF8.self)), row <= Self.maxRow else {
            throw SpreadsheetError.invalidAddress(reference)
        }
        self.row = row
        self.column = column
    }

    public static func < (lhs: Self, rhs: Self) -> Bool {
        (lhs.row, lhs.column) < (rhs.row, rhs.column)
    }

    public var description: String {
        var letters = ""
        var n = column
        while n > 0 {
            n -= 1
            letters.insert(Character(UnicodeScalar(65 + n % 26)!), at: letters.startIndex)
            n /= 26
        }
        return letters + String(row)
    }

    public init(from decoder: any Decoder) throws {
        try self.init(decoder.singleValueContainer().decode(String.self))
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(description)
    }
}

public struct CellRange: Sendable, Hashable, Codable, CustomStringConvertible {
    public let start: CellAddress
    public let end: CellAddress

    public init(start: CellAddress, end: CellAddress) throws {
        guard start.row <= end.row, start.column <= end.column else {
            throw SpreadsheetError.invalidAddress("\(start):\(end)")
        }
        self.start = start
        self.end = end
    }

    package init(uncheckedStart start: CellAddress, end: CellAddress) {
        self.start = CellAddress(uncheckedRow: min(start.row, end.row), column: min(start.column, end.column))
        self.end = CellAddress(uncheckedRow: max(start.row, end.row), column: max(start.column, end.column))
    }

    public init(_ reference: String) throws {
        let parts = reference.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2 else { throw SpreadsheetError.invalidAddress(reference) }
        try self.init(start: CellAddress(String(parts[0])), end: CellAddress(String(parts[1])))
    }

    public var description: String { "\(start):\(end)" }

    public init(from decoder: any Decoder) throws {
        try self.init(decoder.singleValueContainer().decode(String.self))
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(description)
    }
}

public enum SpreadsheetError: Error, Equatable, Sendable {
    case invalidAddress(String)
    case invalidSheetName(String)
    case sheetOutOfRange(Int)
    case invalidWorkbook(String)
    case invalidCell(String)
    case invalidCSV
    case outputTooLarge
}

public enum CellValue: Hashable, Sendable, Codable {
    case blank
    case text(String)
    case number(Double)
    case boolean(Bool)
    case date(Date)
    case error(String)
}

public enum CellBorderLineStyle: String, Sendable, Hashable, Codable, CaseIterable {
    case none
    case thin
    case medium
    case thick
    case double
    case dashed
    case dotted
    case hair
}

public struct CellBorderEdge: Sendable, Hashable, Codable {
    public var style: CellBorderLineStyle
    public var color: String?

    public init(style: CellBorderLineStyle = .thin, color: String? = nil) {
        self.style = style
        self.color = color
    }
}

public struct CellBorders: Sendable, Hashable, Codable {
    public var top: CellBorderEdge?
    public var bottom: CellBorderEdge?
    public var left: CellBorderEdge?
    public var right: CellBorderEdge?

    public init(
        top: CellBorderEdge? = nil,
        bottom: CellBorderEdge? = nil,
        left: CellBorderEdge? = nil,
        right: CellBorderEdge? = nil
    ) {
        self.top = top
        self.bottom = bottom
        self.left = left
        self.right = right
    }

    public static func all(_ style: CellBorderLineStyle = .thin, color: String? = nil) -> CellBorders {
        let edge = CellBorderEdge(style: style, color: color)
        return CellBorders(top: edge, bottom: edge, left: edge, right: edge)
    }

    public var isEmpty: Bool {
        top == nil && bottom == nil && left == nil && right == nil
    }
}

/// Font and background colors are RGB hex strings, optionally prefixed with #.
public struct CellStyle: Hashable, Sendable, Codable {
    public enum Alignment: String, Sendable, Codable {
        case left, center, right, justify, fill, centerContinuous, distributed
    }

    public enum VerticalAlignment: String, Sendable, Codable {
        case top, center, bottom, justify, distributed
    }

    public var fontName: String?
    public var fontSize: Double?
    public var fontColor: String?
    public var backgroundColor: String?
    public var isBold: Bool
    public var isItalic: Bool
    public var isUnderlined: Bool
    public var isStrikethrough: Bool
    public var wrapsText: Bool
    public var shrinkToFit: Bool
    public var alignment: Alignment?
    public var verticalAlignment: VerticalAlignment?
    public var indent: Int?
    public var textRotation: Int?
    public var borders: CellBorders?
    public var numberFormat: String?

    public init(
        fontName: String? = nil,
        fontSize: Double? = nil,
        fontColor: String? = nil,
        backgroundColor: String? = nil,
        isBold: Bool = false,
        isItalic: Bool = false,
        isUnderlined: Bool = false,
        isStrikethrough: Bool = false,
        wrapsText: Bool = false,
        shrinkToFit: Bool = false,
        alignment: Alignment? = nil,
        verticalAlignment: VerticalAlignment? = nil,
        indent: Int? = nil,
        textRotation: Int? = nil,
        borders: CellBorders? = nil,
        numberFormat: String? = nil
    ) {
        self.fontName = fontName
        self.fontSize = fontSize
        self.fontColor = fontColor
        self.backgroundColor = backgroundColor
        self.isBold = isBold
        self.isItalic = isItalic
        self.isUnderlined = isUnderlined
        self.isStrikethrough = isStrikethrough
        self.wrapsText = wrapsText
        self.shrinkToFit = shrinkToFit
        self.alignment = alignment
        self.verticalAlignment = verticalAlignment
        self.indent = indent
        self.textRotation = textRotation
        self.borders = (borders?.isEmpty == true) ? nil : borders
        self.numberFormat = numberFormat
    }
}

public struct CellComment: Sendable, Hashable, Codable {
    public var author: String
    public var text: String

    public init(author: String = "", text: String) {
        self.author = author
        self.text = text
    }
}

public struct WorksheetFreezePane: Sendable, Hashable, Codable {
    public var frozenRows: Int
    public var frozenColumns: Int

    public init(frozenRows: Int = 0, frozenColumns: Int = 0) {
        self.frozenRows = max(0, frozenRows)
        self.frozenColumns = max(0, frozenColumns)
    }
}

public struct Cell: Sendable, Hashable, Codable, ExpressibleByStringLiteral, ExpressibleByIntegerLiteral,
                    ExpressibleByFloatLiteral, ExpressibleByBooleanLiteral {
    /// For a formula, the last cached or evaluated result, or `.blank` when not yet evaluated.
    public var value: CellValue
    public var style: CellStyle
    /// Excel's invariant expression, without the leading equals sign. Call `workbook.recalculate()` to evaluate.
    public var formula: String?
    /// Optional hyperlink target (external URL or internal `'Sheet1'!A1` location).
    public var hyperlink: String?

    public init(
        _ value: CellValue = .blank,
        style: CellStyle = .init(),
        formula: String? = nil,
        hyperlink: String? = nil
    ) {
        self.value = value
        self.style = style
        self.formula = formula.map { $0.hasPrefix("=") ? String($0.dropFirst()) : $0 }
        self.hyperlink = hyperlink
    }

    public init(stringLiteral value: String) { self.init(.text(value)) }
    public init(integerLiteral value: Int) { self.init(.number(Double(value))) }
    public init(floatLiteral value: Double) { self.init(.number(value)) }
    public init(booleanLiteral value: Bool) { self.init(.boolean(value)) }
    public var displayText: String { SpreadsheetFormat.display(self, epoch1904: false) }
}

public struct Worksheet: Sendable, Codable {
    public var name: String
    public var cells: [CellAddress: Cell]
    public var mergedRanges: [CellRange]
    /// One-based column index to Excel character width.
    public var columnWidths: [Int: Double]
    /// One-based row index to height in points.
    public var rowHeights: [Int: Double]
    public var hiddenRows: Set<Int>
    public var hiddenColumns: Set<Int>
    public var isHidden: Bool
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
    var sourcePath: String?

    enum CodingKeys: String, CodingKey {
        case name, cells, mergedRanges, columnWidths, rowHeights, hiddenRows, hiddenColumns, isHidden
        case definedNames, tables, comments, autoFilterRange, freezePane, tabColor, drawings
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
        drawings: [WorksheetDrawing] = []
    ) {
        self.name = name
        self.cells = [:]
        self.mergedRanges = []
        self.columnWidths = [:]
        self.rowHeights = [:]
        self.hiddenRows = []
        self.hiddenColumns = []
        self.isHidden = false
        self.definedNames = definedNames
        self.tables = tables
        self.comments = comments
        self.autoFilterRange = autoFilterRange
        self.freezePane = freezePane
        self.tabColor = tabColor
        self.drawings = drawings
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
        self.isHidden = try container.decodeIfPresent(Bool.self, forKey: .isHidden) ?? false
        self.definedNames = try container.decodeIfPresent([String: String].self, forKey: .definedNames) ?? [:]
        self.tables = try container.decodeIfPresent([SpreadsheetTable].self, forKey: .tables) ?? []
        self.comments = try container.decodeIfPresent([CellAddress: CellComment].self, forKey: .comments) ?? [:]
        self.autoFilterRange = try container.decodeIfPresent(CellRange.self, forKey: .autoFilterRange)
        self.freezePane = try container.decodeIfPresent(WorksheetFreezePane.self, forKey: .freezePane)
        self.tabColor = try container.decodeIfPresent(String.self, forKey: .tabColor)
        self.drawings = try container.decodeIfPresent([WorksheetDrawing].self, forKey: .drawings) ?? []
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
        try container.encode(drawings, forKey: .drawings)
        if !definedNames.isEmpty { try container.encode(definedNames, forKey: .definedNames) }
        if !tables.isEmpty { try container.encode(tables, forKey: .tables) }
        if !comments.isEmpty { try container.encode(comments, forKey: .comments) }
        if let autoFilterRange { try container.encode(autoFilterRange, forKey: .autoFilterRange) }
        if let freezePane { try container.encode(freezePane, forKey: .freezePane) }
        if let tabColor { try container.encode(tabColor, forKey: .tabColor) }
    }

    public subscript(_ address: CellAddress) -> Cell? {
        get { cells[address] }
        set { cells[address] = newValue }
    }

    /// One-based coordinates. Use CellAddress for validation of user input.
    public subscript(_ row: Int, _ column: Int) -> Cell? {
        get { (try? CellAddress(row: row, column: column)).flatMap { cells[$0] } }
        set {
            precondition((1...CellAddress.maxRow).contains(row) && (1...CellAddress.maxColumn).contains(column),
                         "Cell indices must be within the Excel grid")
            if let address = try? CellAddress(row: row, column: column) { cells[address] = newValue }
        }
    }

    public mutating func set(_ cell: Cell?, at reference: String) throws {
        cells[try CellAddress(reference)] = cell
    }

    public func cell(at reference: String) throws -> Cell? {
        cells[try CellAddress(reference)]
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

public struct Workbook: Sendable, Codable {
    public var sheets: [Worksheet]
    public var uses1904DateSystem: Bool
    public var definedNames: [String: String]
    public var properties: DocumentProperties
    var source: SpreadsheetSource?

    enum CodingKeys: String, CodingKey {
        case sheets, uses1904DateSystem, definedNames, properties
    }

    public init(
        sheets: [Worksheet] = [Worksheet(name: "Sheet1")],
        uses1904DateSystem: Bool = false,
        definedNames: [String: String] = [:],
        properties: DocumentProperties = .init()
    ) {
        self.sheets = sheets
        self.uses1904DateSystem = uses1904DateSystem
        self.definedNames = definedNames
        self.properties = properties
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.sheets = try container.decode([Worksheet].self, forKey: .sheets)
        self.uses1904DateSystem = try container.decodeIfPresent(Bool.self, forKey: .uses1904DateSystem) ?? false
        self.definedNames = try container.decodeIfPresent([String: String].self, forKey: .definedNames) ?? [:]
        self.properties = try container.decodeIfPresent(DocumentProperties.self, forKey: .properties) ?? .init()
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(sheets, forKey: .sheets)
        try container.encode(uses1904DateSystem, forKey: .uses1904DateSystem)
        if !definedNames.isEmpty { try container.encode(definedNames, forKey: .definedNames) }
        if !properties.isEmpty { try container.encode(properties, forKey: .properties) }
    }

    public init(contentsOf url: URL, limits: SecurityLimits = .standard) throws {
        try self.init(data: limits.readLocalFile(url), limits: limits)
    }

    public func write(to url: URL) throws {
        guard url.isFileURL else { throw OfficeError.ioError("Expected a local workbook URL") }
        try data().write(to: url, options: .atomic)
    }

    @discardableResult
    public mutating func replaceText(_ target: String, with replacement: String) -> Int {
        guard !target.isEmpty else { return 0 }
        var count = 0
        for sIdx in sheets.indices {
            for (addr, var cell) in sheets[sIdx].cells {
                if case .text(let current) = cell.value, current.contains(target) {
                    let parts = current.components(separatedBy: target)
                    count += parts.count - 1
                    cell.value = .text(parts.joined(separator: replacement))
                    sheets[sIdx].cells[addr] = cell
                }
            }
        }
        return count
    }
}
