import Foundation
import SwiftOfficeCore
import SwiftOfficeRender

/// One-based Excel coordinates. Absolute references such as `$AB$3` are accepted.
public struct CellAddress: Hashable, Comparable, Sendable, Codable, CustomStringConvertible {
    public static let maxRow = 1_048_576
    public static let maxColumn = 16_384

    public struct ParsedA1: Equatable, Sendable {
        public let address: CellAddress
        public let columnAbsolute: Bool
        public let rowAbsolute: Bool

        public init(address: CellAddress, columnAbsolute: Bool, rowAbsolute: Bool) {
            self.address = address
            self.columnAbsolute = columnAbsolute
            self.rowAbsolute = rowAbsolute
        }
    }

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
        guard let parsed = Self.parseA1UTF8(reference, trimWhitespace: false) else {
            throw SpreadsheetError.invalidAddress(reference)
        }
        self.row = parsed.address.row
        self.column = parsed.address.column
    }

    public static func < (lhs: Self, rhs: Self) -> Bool {
        (lhs.row, lhs.column) < (rhs.row, rhs.column)
    }

    public var description: String {
        formattedA1(columnAbsolute: false, rowAbsolute: false)
    }

    public static func columnIndex(from letters: Substring) -> Int? {
        let utf8 = letters.utf8
        var count = 0
        var result = 0
        for byte in utf8 {
            count += 1
            if count > 3 { return nil }
            let upper: UInt8
            if byte >= 65 && byte <= 90 {
                upper = byte
            } else if byte >= 97 && byte <= 122 {
                upper = byte - 32
            } else {
                return nil
            }
            result = result * 26 + Int(upper - 64)
        }
        guard count >= 1 && result >= 1 && result <= Self.maxColumn else { return nil }
        return result
    }

    public static func columnName(for index: Int) -> String {
        guard index >= 1 else { return "" }
        var buf: (UInt8, UInt8, UInt8, UInt8) = (0, 0, 0, 0)
        var n = index
        var len = 0
        withUnsafeMutableBytes(of: &buf) { ptr in
            while n > 0 && len < 4 {
                n -= 1
                ptr[3 - len] = UInt8(65 + (n % 26))
                n /= 26
                len += 1
            }
        }
        return withUnsafeBytes(of: &buf) { ptr in
            let slice = UnsafeBufferPointer(
                start: ptr.baseAddress?.assumingMemoryBound(to: UInt8.self).advanced(by: 4 - len),
                count: len
            )
            return String(decoding: slice, as: UTF8.self)
        }
    }

    public static func parseA1Cell(_ text: String) -> ParsedA1? {
        parseA1UTF8(text, trimWhitespace: true)
    }

    private static func parseA1UTF8(_ text: String, trimWhitespace: Bool) -> ParsedA1? {
        var copy = text
        return copy.withUTF8 { buf in
            var i = 0
            var end = buf.count
            if trimWhitespace {
                while i < end && (buf[i] == 32 || buf[i] == 9) { i += 1 }
                while end > i && (buf[end - 1] == 32 || buf[end - 1] == 9) { end -= 1 }
            }
            guard i < end else { return nil }

            var colAbs = false
            if buf[i] == 36 { // '$'
                colAbs = true
                i += 1
            }

            var col = 0
            var colLen = 0
            while i < end {
                let b = buf[i]
                let upper: UInt8
                if b >= 65 && b <= 90 {
                    upper = b
                } else if b >= 97 && b <= 122 {
                    upper = b - 32
                } else {
                    break
                }
                colLen += 1
                if colLen > 3 { return nil }
                col = col * 26 + Int(upper - 64)
                i += 1
            }
            guard colLen >= 1 && col >= 1 && col <= Self.maxColumn else { return nil }

            var rowAbs = false
            if i < end && buf[i] == 36 { // '$'
                rowAbs = true
                i += 1
            }

            guard i < end && buf[i] >= 49 && buf[i] <= 57 else { return nil } // No leading '0'
            var row = 0
            while i < end {
                let b = buf[i]
                guard b >= 48 && b <= 57 else { return nil }
                row = row * 10 + Int(b - 48)
                if row > Self.maxRow { return nil }
                i += 1
            }
            guard row >= 1 else { return nil }
            return ParsedA1(
                address: CellAddress(uncheckedRow: row, column: col),
                columnAbsolute: colAbs,
                rowAbsolute: rowAbs
            )
        }
    }

    public func formattedA1(columnAbsolute: Bool = false, rowAbsolute: Bool = false) -> String {
        var buf: (
            UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
            UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8
        ) = (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
        var pos = 0
        withUnsafeMutableBytes(of: &buf) { ptr in
            if columnAbsolute {
                ptr[pos] = 36
                pos += 1
            }
            var colTmp: (UInt8, UInt8, UInt8, UInt8) = (0, 0, 0, 0)
            var c = column
            var cLen = 0
            withUnsafeMutableBytes(of: &colTmp) { cPtr in
                while c > 0 && cLen < 4 {
                    c -= 1
                    cPtr[cLen] = UInt8(65 + (c % 26))
                    c /= 26
                    cLen += 1
                }
                while cLen > 0 {
                    cLen -= 1
                    ptr[pos] = cPtr[cLen]
                    pos += 1
                }
            }
            if rowAbsolute {
                ptr[pos] = 36
                pos += 1
            }
            var rowTmp: (UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8) = (0, 0, 0, 0, 0, 0, 0, 0)
            var r = row
            var rLen = 0
            withUnsafeMutableBytes(of: &rowTmp) { rPtr in
                if r == 0 {
                    rPtr[0] = 48
                    rLen = 1
                } else {
                    while r > 0 && rLen < 8 {
                        rPtr[rLen] = UInt8(48 + (r % 10))
                        r /= 10
                        rLen += 1
                    }
                }
                while rLen > 0 {
                    rLen -= 1
                    ptr[pos] = rPtr[rLen]
                    pos += 1
                }
            }
        }
        return withUnsafeBytes(of: &buf) { ptr in
            let slice = UnsafeBufferPointer(
                start: ptr.baseAddress?.assumingMemoryBound(to: UInt8.self),
                count: pos
            )
            return String(decoding: slice, as: UTF8.self)
        }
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

    public var normalized: CellRange {
        if start.row <= end.row && start.column <= end.column { return self }
        return CellRange(uncheckedStart: start, end: end)
    }

    public var rowCount: Int {
        abs(end.row - start.row) + 1
    }

    public var columnCount: Int {
        abs(end.column - start.column) + 1
    }

    public func contains(_ address: CellAddress) -> Bool {
        let minR = min(start.row, end.row)
        let maxR = max(start.row, end.row)
        let minC = min(start.column, end.column)
        let maxC = max(start.column, end.column)
        return address.row >= minR && address.row <= maxR &&
               address.column >= minC && address.column <= maxC
    }

    public func intersection(with other: CellRange) -> CellRange? {
        let a = self.normalized
        let b = other.normalized
        let minR = max(a.start.row, b.start.row)
        let maxR = min(a.end.row, b.end.row)
        let minC = max(a.start.column, b.start.column)
        let maxC = min(a.end.column, b.end.column)
        guard minR <= maxR && minC <= maxC else { return nil }
        return CellRange(
            uncheckedStart: CellAddress(uncheckedRow: minR, column: minC),
            end: CellAddress(uncheckedRow: maxR, column: maxC)
        )
    }

    public func boundingUnion(with other: CellRange) -> CellRange {
        let a = self.normalized
        let b = other.normalized
        return CellRange(
            uncheckedStart: CellAddress(
                uncheckedRow: min(a.start.row, b.start.row),
                column: min(a.start.column, b.start.column)
            ),
            end: CellAddress(
                uncheckedRow: max(a.end.row, b.end.row),
                column: max(a.end.column, b.end.column)
            )
        )
    }

    public init(from decoder: any Decoder) throws {
        try self.init(decoder.singleValueContainer().decode(String.self))
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(description)
    }
}

public enum SpreadsheetError: Error, Equatable, Sendable, CustomStringConvertible, LocalizedError {
    case invalidAddress(String)
    case invalidSheetName(String)
    case sheetOutOfRange(Int)
    case invalidWorkbook(String)
    case invalidCell(String)
    case invalidCSV
    case outputTooLarge

    public var description: String {
        switch self {
        case .invalidAddress(let ref):
            return "Invalid cell address or range: '\(ref)'."
        case .invalidSheetName(let name):
            return "Invalid worksheet name: '\(name)'."
        case .sheetOutOfRange(let index):
            return "Worksheet index \(index) is out of range."
        case .invalidWorkbook(let detail):
            return "Invalid SpreadsheetML workbook: \(detail)"
        case .invalidCell(let detail):
            return "Invalid cell: \(detail)"
        case .invalidCSV:
            return "Malformed RFC 4180 CSV data."
        case .outputTooLarge:
            return "Spreadsheet output exceeds maximum grid limits."
        }
    }

    public var errorDescription: String? { description }
}

public enum CellValue: Hashable, Sendable, Codable {
    case blank
    case text(String)
    case number(Double)
    case boolean(Bool)
    case date(Date)
    case error(String)

    public var stringValue: String? {
        if case .text(let s) = self { return s }
        return nil
    }

    public var doubleValue: Double? {
        if case .number(let n) = self { return n }
        return nil
    }

    public var intValue: Int? {
        guard case .number(let n) = self, n.isFinite,
              n >= Double(Int.min), n < Double(Int.max) else {
            return nil
        }
        return Int(n)
    }

    public var boolValue: Bool? {
        if case .boolean(let b) = self { return b }
        return nil
    }

    public var errorCode: String? {
        if case .error(let e) = self { return e }
        return nil
    }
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

/// ECMA-376 worksheet page margins in inches (`<pageMargins>`).
public struct WorksheetPageMargins: Sendable, Hashable, Codable {
    public var left: Double
    public var right: Double
    public var top: Double
    public var bottom: Double
    public var header: Double
    public var footer: Double

    public init(
        left: Double = 0.7,
        right: Double = 0.7,
        top: Double = 0.75,
        bottom: Double = 0.75,
        header: Double = 0.3,
        footer: Double = 0.3
    ) {
        self.left = left
        self.right = right
        self.top = top
        self.bottom = bottom
        self.header = header
        self.footer = footer
    }
}

/// ECMA-376 worksheet page setup and print scaling (`<pageSetup>` & `<pageMargins>`).
public struct WorksheetPageSetup: Sendable, Hashable, Codable {
    public enum Orientation: String, Sendable, Hashable, Codable {
        case `default`
        case portrait
        case landscape
    }

    public var orientation: Orientation
    public var paperSize: Int?
    public var scale: Int?
    public var fitToWidth: Int?
    public var fitToHeight: Int?
    public var margins: WorksheetPageMargins?

    public init(
        orientation: Orientation = .default,
        paperSize: Int? = nil,
        scale: Int? = nil,
        fitToWidth: Int? = nil,
        fitToHeight: Int? = nil,
        margins: WorksheetPageMargins? = nil
    ) {
        self.orientation = orientation
        self.paperSize = paperSize
        self.scale = scale
        self.fitToWidth = fitToWidth
        self.fitToHeight = fitToHeight
        self.margins = margins
    }
}

/// ECMA-376 worksheet cell data validation rule (`<dataValidation>`).
public struct DataValidation: Sendable, Hashable, Codable {
    public enum ValidationType: String, Sendable, Hashable, Codable {
        case none
        case whole
        case decimal
        case list
        case date
        case time
        case textLength
        case custom
    }

    public enum Operator: String, Sendable, Hashable, Codable {
        case between
        case notBetween
        case equal
        case notEqual
        case lessThan
        case lessThanOrEqual
        case greaterThan
        case greaterThanOrEqual
    }

    public enum ErrorStyle: String, Sendable, Hashable, Codable {
        case stop
        case warning
        case information
    }

    public var ranges: [CellRange]
    public var type: ValidationType
    public var `operator`: Operator?
    public var allowBlank: Bool
    public var showInputMessage: Bool
    public var showErrorMessage: Bool
    public var errorStyle: ErrorStyle
    public var formula1: String?
    public var formula2: String?
    public var promptTitle: String?
    public var prompt: String?
    public var errorTitle: String?
    public var error: String?

    public init(
        ranges: [CellRange],
        type: ValidationType = .list,
        operator: Operator? = nil,
        allowBlank: Bool = true,
        showInputMessage: Bool = true,
        showErrorMessage: Bool = true,
        errorStyle: ErrorStyle = .stop,
        formula1: String? = nil,
        formula2: String? = nil,
        promptTitle: String? = nil,
        prompt: String? = nil,
        errorTitle: String? = nil,
        error: String? = nil
    ) {
        self.ranges = ranges
        self.type = type
        self.operator = `operator`
        self.allowBlank = allowBlank
        self.showInputMessage = showInputMessage
        self.showErrorMessage = showErrorMessage
        self.errorStyle = errorStyle
        self.formula1 = formula1
        self.formula2 = formula2
        self.promptTitle = promptTitle
        self.prompt = prompt
        self.errorTitle = errorTitle
        self.error = error
    }
}

/// ECMA-376 worksheet conditional formatting rule (`<conditionalFormatting><cfRule>`).
public struct ConditionalFormatRule: Sendable, Hashable, Codable {
    public enum RuleType: String, Sendable, Hashable, Codable {
        case cellIs
        case expression
        case containsText
        case notContainsText
        case beginsWith
        case endsWith
        case duplicateValues
        case uniqueValues
        case blanks
        case notBlanks
        case containsErrors
        case notContainsErrors
        case top10
        case aboveAverage
        case colorScale
    }

    public var ranges: [CellRange]
    public var type: RuleType
    public var priority: Int
    public var `operator`: DataValidation.Operator?
    public var formulas: [String]
    public var text: String?
    public var rank: Int?
    public var percent: Bool
    public var bottom: Bool
    public var style: CellStyle?
    public var colorScaleColors: [String]

    public init(
        ranges: [CellRange],
        type: RuleType,
        priority: Int = 1,
        operator: DataValidation.Operator? = nil,
        formulas: [String] = [],
        text: String? = nil,
        rank: Int? = nil,
        percent: Bool = false,
        bottom: Bool = false,
        style: CellStyle? = nil,
        colorScaleColors: [String] = []
    ) {
        self.ranges = ranges
        self.type = type
        self.priority = max(1, priority)
        self.operator = `operator`
        self.formulas = formulas
        self.text = text
        self.rank = rank
        self.percent = percent
        self.bottom = bottom
        self.style = style
        self.colorScaleColors = colorScaleColors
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
    /// True when this cell's value was populated by an upstream dynamic-array spill rather than authored directly.
    public internal(set) var isSpilledValue: Bool = false
    /// Multi-cell target range when this cell is the anchor of an evaluated dynamic-array spill.
    package var spillTargetRange: CellRange?

    enum CodingKeys: String, CodingKey {
        case value, style, formula, hyperlink
    }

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

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.value == rhs.value &&
        lhs.style == rhs.style &&
        lhs.formula == rhs.formula &&
        lhs.hyperlink == rhs.hyperlink
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(value)
        hasher.combine(style)
        hasher.combine(formula)
        hasher.combine(hyperlink)
    }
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
    /// Page setup and print margins (`<pageSetup>` & `<pageMargins>`), if configured.
    public var pageSetup: WorksheetPageSetup?
    /// Data validation rules (`<dataValidations>`) on this worksheet.
    public var dataValidations: [DataValidation] = []
    /// Conditional formatting rules (`<conditionalFormatting>`) on this worksheet.
    public var conditionalFormats: [ConditionalFormatRule] = []
    /// In-cell sparkline groups (`<x14:sparklineGroups>`) on this worksheet.
    public var sparklineGroups: [SparklineGroup] = []
    var sourcePath: String?

    enum CodingKeys: String, CodingKey {
        case name, cells, mergedRanges, columnWidths, rowHeights, hiddenRows, hiddenColumns, isHidden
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
        self.isHidden = try container.decodeIfPresent(Bool.self, forKey: .isHidden) ?? false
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
        try data().write(to: url, options: .atomic)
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
