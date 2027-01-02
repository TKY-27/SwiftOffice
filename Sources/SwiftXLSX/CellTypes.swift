import Foundation
import SwiftOfficeCore
import SwiftOfficeRender

/// The position of one cell. Rows and columns count from 1.
public struct CellAddress: Hashable, Comparable, Sendable, Codable, CustomStringConvertible {
    public static let maxRow = 1_048_576
    public static let maxColumn = 16_384

    package struct ParsedA1: Equatable, Sendable {
        public let address: CellAddress
        public let isColumnAbsolute: Bool
        public let isRowAbsolute: Bool

        public init(address: CellAddress, isColumnAbsolute: Bool, isRowAbsolute: Bool) {
            self.address = address
            self.isColumnAbsolute = isColumnAbsolute
            self.isRowAbsolute = isRowAbsolute
        }
    }

    /// From 1 to 1,048,576.
    public let row: Int
    /// From 1 (A) to 16,384 (XFD).
    public let column: Int

    /// Throws `OfficeError.invalidArgument` outside the Excel grid.
    public init(row: Int, column: Int) throws {
        guard (1...Self.maxRow).contains(row), (1...Self.maxColumn).contains(column) else {
            throw OfficeError.invalidAddress("row \(row), column \(column)")
        }
        self.row = row
        self.column = column
    }

    package init(uncheckedRow row: Int, column: Int) {
        self.row = min(max(row, 1), Self.maxRow)
        self.column = min(max(column, 1), Self.maxColumn)
    }

    /// A reference such as `B2`, `aa10` or `$B$2`. The dollar signs are not kept.
    ///
    /// Throws `OfficeError.invalidArgument` for spaces, sheet names, ranges and cells outside the Excel grid.
    public init(_ reference: String) throws {
        guard let parsed = Self.parseA1UTF8(reference, trimWhitespace: false) else {
            throw OfficeError.invalidAddress(reference)
        }
        self.row = parsed.address.row
        self.column = parsed.address.column
    }

    /// Row by row, and by column within a row.
    public static func < (lhs: Self, rhs: Self) -> Bool {
        (lhs.row, lhs.column) < (rhs.row, rhs.column)
    }

    public func hash(into hasher: inout Hasher) {
        // 1 <= column <= 16_384 fits in 15 bits (2^15 = 32_768) and UInt64(bitPattern:) never traps for any Int.
        hasher.combine((UInt64(bitPattern: Int64(row)) << 15) | UInt64(bitPattern: Int64(column)))
    }

    public var description: String {
        formattedA1(isColumnAbsolute: false, isRowAbsolute: false)
    }

    package static func columnIndex(from letters: Substring) -> Int? {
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

    /// Letters of a column counted from 1: 28 gives `AB`. Below 1 the result is empty.
    /// Excel has no column behind 16,384 (`XFD`), but its letters are given all the same.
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

    package static func parseA1Cell(_ text: String) -> ParsedA1? {
        parseA1UTF8(text, trimWhitespace: true)
    }

    private static func parseA1UTF8(_ text: String, trimWhitespace: Bool) -> ParsedA1? {
        var copy = text
        return copy.withUTF8 { parseA1UTF8($0, trimWhitespace: trimWhitespace) }
    }

    static func parseA1UTF8(_ buf: UnsafeBufferPointer<UInt8>, trimWhitespace: Bool) -> ParsedA1? {
        var i = 0
        var end = buf.count
        if trimWhitespace {
            while i < end && (buf[i] == 32 || buf[i] == 9) { i += 1 }
            while end > i && (buf[end - 1] == 32 || buf[end - 1] == 9) { end -= 1 }
        }
        guard i < end else { return nil }

        var colAbs = false
        if buf[i] == 36 {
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
        if i < end && buf[i] == 36 {
            rowAbs = true
            i += 1
        }

        guard i < end && buf[i] >= 49 && buf[i] <= 57 else { return nil }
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
            isColumnAbsolute: colAbs,
            isRowAbsolute: rowAbs
        )
    }

    private struct A1StackBuffer16 {
        var lo: UInt64 = 0
        var hi: UInt64 = 0
    }

    /// The reference with `$` in front of the column, the row or both, as formulas use it.
    public func formattedA1(isColumnAbsolute: Bool = false, isRowAbsolute: Bool = false) -> String {
        var buf = A1StackBuffer16()
        var pos = 0
        withUnsafeMutableBytes(of: &buf) { ptr in
            if isColumnAbsolute {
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
            if isRowAbsolute {
                ptr[pos] = 36
                pos += 1
            }
            var rowTmp: UInt64 = 0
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

/// JSON has cells as `{"B2": ...}`.
extension CellAddress: CodingKeyRepresentable {
    private struct Key: CodingKey {
        let stringValue: String
        var intValue: Int? { nil }
        init(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    public var codingKey: any CodingKey { Key(stringValue: description) }

    public init?(codingKey: some CodingKey) {
        guard let address = try? CellAddress(codingKey.stringValue) else { return nil }
        self = address
    }
}

/// A rectangle of cells, including both corners.
public struct CellRange: Sendable, Hashable, Codable, CustomStringConvertible {
    public let start: CellAddress
    public let end: CellAddress

    /// Throws `OfficeError.invalidArgument` unless `start` is the top-left and `end` the bottom-right corner.
    public init(start: CellAddress, end: CellAddress) throws {
        guard start.row <= end.row, start.column <= end.column else {
            throw OfficeError.invalidAddress("\(start):\(end)")
        }
        self.start = start
        self.end = end
    }

    package init(uncheckedStart start: CellAddress, end: CellAddress) {
        self.start = CellAddress(uncheckedRow: min(start.row, end.row), column: min(start.column, end.column))
        self.end = CellAddress(uncheckedRow: max(start.row, end.row), column: max(start.column, end.column))
    }

    /// A reference such as `A1:C9`. A single cell needs both parts: `A1:A1`.
    ///
    /// Throws `OfficeError.invalidArgument` for sheet names, whole rows or columns, and corners in the wrong order.
    public init(_ reference: String) throws {
        let parts = reference.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2 else { throw OfficeError.invalidAddress(reference) }
        try self.init(start: CellAddress(String(parts[0])), end: CellAddress(String(parts[1])))
    }

    public var description: String { "\(start):\(end)" }

    /// The range with its corners in order. Every range that a program can create already is.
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

    /// A whole sheet has 2^34 cells, more than a 32-bit `Int` holds.
    package var cellCount: Int64 { Int64(rowCount) * Int64(columnCount) }

    public func contains(_ address: CellAddress) -> Bool {
        let minR = min(start.row, end.row)
        let maxR = max(start.row, end.row)
        let minC = min(start.column, end.column)
        let maxC = max(start.column, end.column)
        return address.row >= minR && address.row <= maxR &&
               address.column >= minC && address.column <= maxC
    }

    public func intersects(_ other: CellRange) -> Bool {
        let aMinR = min(start.row, end.row)
        let aMaxR = max(start.row, end.row)
        let aMinC = min(start.column, end.column)
        let aMaxC = max(start.column, end.column)
        let bMinR = min(other.start.row, other.end.row)
        let bMaxR = max(other.start.row, other.end.row)
        let bMinC = min(other.start.column, other.end.column)
        let bMaxC = max(other.start.column, other.end.column)
        return max(aMinR, bMinR) <= min(aMaxR, bMaxR) &&
               max(aMinC, bMinC) <= min(aMaxC, bMaxC)
    }

    /// The cells that are in both ranges, or `nil` when there are none.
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

    /// The smallest range that contains both.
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

/// Value stored in a cell or produced by its formula. Expressible as a literal (`"Item"`, `12`, `1.5`, `true`).
///
/// New cases can appear in minor versions, so write a `default` branch.
public enum CellValue: Hashable, Sendable, Codable, ExpressibleByStringLiteral, ExpressibleByIntegerLiteral,
                       ExpressibleByFloatLiteral, ExpressibleByBooleanLiteral {
    public init(stringLiteral value: String) { self = .text(value) }
    public init(integerLiteral value: Int) { self = .number(Double(value)) }
    public init(floatLiteral value: Double) { self = .number(value) }
    public init(booleanLiteral value: Bool) { self = .boolean(value) }

    case blank
    /// At most 32,767 characters (UTF-16).
    case text(String)
    /// Must be finite. Excel keeps 15 digits.
    case number(Double)
    case boolean(Bool)
    /// A moment in UTC. Excel stores it as a number, so set a date format in `CellStyle.numberFormat` or take the
    /// default.
    case date(Date)
    /// An error such as `#N/A`.
    case error(ExcelError)

    /// Also false for text that only differs in how its characters are encoded.
    public static func == (lhs: Self, rhs: Self) -> Bool {
        switch (lhs, rhs) {
        case (.blank, .blank): true
        case (.text(let first), .text(let second)): first.isExactly(second)
        case (.number(let first), .number(let second)): first == second
        case (.boolean(let first), .boolean(let second)): first == second
        case (.date(let first), .date(let second)): first == second
        case (.error(let first), .error(let second)): first == second
        default: false
        }
    }

    /// The text, or `nil` for any other kind of value, also for numbers. See `Cell.displayText(uses1904DateSystem:)`.
    public var stringValue: String? {
        if case .text(let s) = self { return s }
        return nil
    }

    /// The number, or `nil` for any other kind of value, also for dates.
    public var doubleValue: Double? {
        if case .number(let n) = self { return n }
        return nil
    }

    /// The number without its fraction: 2.9 gives 2. `nil` for other kinds and for numbers that do not fit.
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

    /// The error, or `nil` for any other kind of value. Its `rawValue` is the text in the cell.
    public var errorValue: ExcelError? {
        if case .error(let e) = self { return e }
        return nil
    }
}

/// Line of a cell border.
public enum CellBorderLineStyle: String, Sendable, Hashable, Codable, CaseIterable {
    case none
    case thin
    case medium
    case dashed
    case dotted
    case thick
    case double
    /// The finest line, made of tiny dots.
    case hair
    case mediumDashed
    case dashDot
    case mediumDashDot
    case dashDotDot
    case mediumDashDotDot
    /// Slanted dashes and dots of medium width.
    case slantDashDot
}

/// One side of a cell border.
public struct CellBorderEdge: Sendable, Hashable, Codable {
    public var style: CellBorderLineStyle
    /// `nil` means the automatic color, normally black.
    public var color: OfficeColor?

    public init(style: CellBorderLineStyle = .thin, color: OfficeColor? = nil) {
        self.style = style
        self.color = color
    }
}

/// Lines around and across a cell. `nil` means no line.
public struct CellBorders: Sendable, Hashable, Codable {
    public var top: CellBorderEdge?
    public var bottom: CellBorderEdge?
    public var left: CellBorderEdge?
    public var right: CellBorderEdge?
    /// Stroke style for diagonal borders. Requires `hasDiagonalUp` or `hasDiagonalDown` to render.
    public var diagonal: CellBorderEdge?
    /// From the bottom-left to the top-right corner.
    public var hasDiagonalUp: Bool
    /// From the top-left to the bottom-right corner.
    public var hasDiagonalDown: Bool

    public init(
        top: CellBorderEdge? = nil,
        bottom: CellBorderEdge? = nil,
        left: CellBorderEdge? = nil,
        right: CellBorderEdge? = nil,
        diagonal: CellBorderEdge? = nil,
        hasDiagonalUp: Bool = false,
        hasDiagonalDown: Bool = false
    ) {
        self.top = top
        self.bottom = bottom
        self.left = left
        self.right = right
        self.diagonal = diagonal
        self.hasDiagonalUp = hasDiagonalUp
        self.hasDiagonalDown = hasDiagonalDown
    }

    /// The same line on the four sides, without diagonals.
    public static func all(_ style: CellBorderLineStyle = .thin, color: OfficeColor? = nil) -> CellBorders {
        let edge = CellBorderEdge(style: style, color: color)
        return CellBorders(top: edge, bottom: edge, left: edge, right: edge)
    }

    public var isEmpty: Bool {
        top == nil && bottom == nil && left == nil && right == nil
            && diagonal == nil && !hasDiagonalUp && !hasDiagonalDown
    }
}

/// What Excel prevents when the sheet is protected. SwiftOffice cannot protect a sheet itself.
public struct CellProtection: Sendable, Hashable, Codable {
    /// The cell cannot be edited.
    public var isLocked: Bool
    /// The formula is not shown.
    public var isHidden: Bool

    public init(isLocked: Bool = true, isHidden: Bool = false) {
        self.isLocked = isLocked
        self.isHidden = isHidden
    }
}

/// A note on a cell. Excel stores no date or initials for it.
public struct CellComment: Sendable, Hashable, Codable {
    public var author: String
    public var text: String

    public init(author: String = "", text: String) {
        self.author = author
        self.text = text
    }

    /// Also false for text that only differs in how its characters are encoded.
    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.author.isExactly(rhs.author) && lhs.text.isExactly(rhs.text)
    }
}

/// Rows at the top and columns at the left that stay visible while scrolling.
public struct WorksheetFreezePane: Sendable, Hashable, Codable {
    /// Number of rows, not the row of a cell.
    public var frozenRows: Int
    /// Number of columns.
    public var frozenColumns: Int

    public init(frozenRows: Int = 0, frozenColumns: Int = 0) {
        self.frozenRows = max(0, frozenRows)
        self.frozenColumns = max(0, frozenColumns)
    }
}

/// Margins of the printed page in inches.
public struct WorksheetPageMargins: Sendable, Hashable, Codable {
    public var left: Double
    public var right: Double
    public var top: Double
    public var bottom: Double
    /// From the edge of the paper to the header.
    public var header: Double
    /// From the edge of the paper to the footer.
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

/// Paper, scale and margins for printing and for the pages that SwiftOffice draws.
public struct WorksheetPageSetup: Sendable, Hashable, Codable {
    /// `default` leaves the choice to the printer.
    public enum Orientation: String, Sendable, Hashable, Codable {
        case `default`
        case portrait
        case landscape
    }

    public var orientation: Orientation
    /// Paper code of Excel: 1 is US Letter, 5 is US Legal, 8 is A3, 9 is A4, 11 is A5. SwiftOffice draws A4 for `nil`.
    public var paperSize: Int?
    /// Print size in percent, from 10 to 400. Not used together with `fitToWidth` and `fitToHeight`.
    public var scale: Int?
    /// Number of pages next to each other that the sheet is made to fit. 0 means any number, and `nil` means 1 when
    /// `fitToHeight` is set.
    public var fitToWidth: Int?
    /// Number of pages below each other that the sheet is made to fit. 0 means any number, and `nil` means 1 when
    /// `fitToWidth` is set.
    public var fitToHeight: Int?
    /// `nil` means the usual margins of Excel.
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

/// A rule for what users may type into cells. Excel applies it to new input, not to values that are already there;
/// `Workbook.validate()` reports those.
public struct DataValidation: Sendable, Hashable, Codable {
    /// Kind of value that is allowed.
    public enum ValidationType: String, Sendable, Hashable, Codable {
        case none
        /// A whole number within the limits.
        case whole
        case decimal
        /// One of the entries of `formula1`.
        case list
        case date
        case time
        /// Text whose number of characters is within the limits.
        case textLength
        /// Anything for which the formula in `formula1` is TRUE.
        case custom
    }

    /// How the value is compared with `formula1`, and with `formula2` for `between` and `notBetween`.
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

    /// What happens after wrong input. `stop` refuses it; the others let the user keep it.
    public enum ErrorStyle: String, Sendable, Hashable, Codable {
        case stop
        case warning
        case information
    }

    public var ranges: [CellRange]
    public var type: ValidationType
    /// `nil` means `between`.
    public var `operator`: Operator?
    public var allowsBlank: Bool
    public var showsInputMessage: Bool
    public var showsErrorMessage: Bool
    public var errorStyle: ErrorStyle
    /// The lower or only limit, with or without `=`. For a list, the entries in quotes, `"\"red,green\""`, or a range
    /// such as `Data!$A$1:$A$9`.
    public var formula1: String?
    /// The upper limit for `between` and `notBetween`.
    public var formula2: String?
    /// Title of the hint that appears when the cell is selected.
    public var promptTitle: String?
    /// Text of that hint.
    public var prompt: String?
    /// Title of the message after wrong input.
    public var errorTitle: String?
    /// Text of the message after wrong input. `nil` shows the text of Excel.
    public var error: String?

    public init(
        ranges: [CellRange],
        type: ValidationType = .list,
        operator: Operator? = nil,
        allowsBlank: Bool = true,
        showsInputMessage: Bool = true,
        showsErrorMessage: Bool = true,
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
        self.allowsBlank = allowsBlank
        self.showsInputMessage = showsInputMessage
        self.showsErrorMessage = showsErrorMessage
        self.errorStyle = errorStyle
        self.formula1 = formula1
        self.formula2 = formula2
        self.promptTitle = promptTitle
        self.prompt = prompt
        self.errorTitle = errorTitle
        self.error = error
    }
}

/// Conditional formatting rule applied to cells matching a predicate or value range.
public struct ConditionalFormatRule: Sendable, Hashable, Codable {
    /// When the rule applies to a cell.
    public enum RuleType: String, Sendable, Hashable, Codable {
        /// The value compares as `operator` says with the first formula, and the second one for `between`.
        case cellIs
        /// The first formula is TRUE.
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
        /// The value is among the highest `rank` values, or the lowest with `bottom`.
        case top10
        /// The value is above the average, or below it with `bottom`.
        case aboveAverage
        /// The background runs through `colorScaleColors` from the lowest to the highest value.
        case colorScale
        /// The value is a date in a period around the current day. Without a period from a file, this is today.
        case timePeriod
        /// A bar whose length follows the value. Its look comes from the file; a new rule gets a blue bar.
        case dataBar
        /// An icon for the size of the value. The icons come from the file; a new rule gets three traffic lights.
        case iconSet
    }

    public var ranges: [CellRange]
    public var type: RuleType {
        didSet { if type != oldValue { details?.forgetType(from: oldValue, to: type) } }
    }
    /// The rule with the lowest number wins where rules disagree. Give each rule of a sheet its own number.
    public var priority: Int
    public var `operator`: DataValidation.Operator?
    /// With or without `=`. Relative references are written for the first cell of `ranges`. If there are several, it is the
    /// top-left corner of the area around all of them.
    public var formulas: [String]
    /// The text to look for in the rules about text.
    public var text: String?
    /// Number of values for `top10`, or a percentage when `isPercent` is set.
    public var rank: Int?
    public var isPercent: Bool
    /// Turns `top10` and `aboveAverage` around.
    public var isBottom: Bool
    /// Differential formatting applied when the rule matches; only non-default properties take effect.
    public var style: CellStyle? {
        didSet { format = style?.differentialFormat }
    }
    /// Additional differential formatting attributes preserved from the source file beyond `style`.
    var format: DifferentialFormat?
    /// Two or three colors of six hexadecimal digits: for the lowest value, the middle and the highest value.
    public var colorScaleColors: [OfficeColor]
    /// Where these colors stand in the file that the rule comes from. `nil` is the lowest value, the median and the highest.
    var colorScaleStops: [ColorScaleStop]?
    var details: ConditionalFormatDetails?
    /// Only in the workbook that the rule was read with.
    var source = Untracked<ConditionalFormatSource>()

    private enum CodingKeys: String, CodingKey {
        case ranges, type, priority, `operator`, formulas, text, rank, isPercent, isBottom, style, format, colorScaleColors
        case colorScaleStops, details
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        ranges = try container.decode([CellRange].self, forKey: .ranges)
        type = try container.decode(RuleType.self, forKey: .type)
        priority = try container.decode(Int.self, forKey: .priority)
        self.operator = try container.decodeIfPresent(DataValidation.Operator.self, forKey: .operator)
        formulas = try container.decode([String].self, forKey: .formulas)
        text = try container.decodeIfPresent(String.self, forKey: .text)
        rank = try container.decodeIfPresent(Int.self, forKey: .rank)
        isPercent = try container.decode(Bool.self, forKey: .isPercent)
        isBottom = try container.decode(Bool.self, forKey: .isBottom)
        style = try container.decodeIfPresent(CellStyle.self, forKey: .style)
        format = try container.decodeIfPresent(DifferentialFormat.self, forKey: .format)
        colorScaleColors = try container.decode([OfficeColor].self, forKey: .colorScaleColors)
        colorScaleStops = try container.decodeIfPresent([ColorScaleStop].self, forKey: .colorScaleStops)
        details = try container.decodeIfPresent(ConditionalFormatDetails.self, forKey: .details)
        // The style brings its format along when it is edited, and another style replaces both.
        if let format, let style { self.style?.sourceProvenance = StyleProvenance(format, of: style) }
    }

    public init(
        ranges: [CellRange],
        type: RuleType,
        priority: Int = 1,
        operator: DataValidation.Operator? = nil,
        formulas: [String] = [],
        text: String? = nil,
        rank: Int? = nil,
        isPercent: Bool = false,
        isBottom: Bool = false,
        style: CellStyle? = nil,
        colorScaleColors: [OfficeColor] = []
    ) {
        self.ranges = ranges
        self.type = type
        self.priority = max(1, priority)
        self.operator = `operator`
        self.formulas = formulas
        self.text = text
        self.rank = rank
        self.isPercent = isPercent
        self.isBottom = isBottom
        self.style = style
        format = style?.differentialFormat
        self.colorScaleColors = colorScaleColors
    }
}

/// `cfvo`: the value at which a color of a color scale stands, a data bar starts or ends, or an icon begins.
struct ColorScaleStop: Sendable, Hashable, Codable {
    enum Kind: String, Sendable, Hashable, Codable {
        case min, max, num, percent, percentile, formula
        /// The lowest value or 0, and the highest value or 0. Only in the extension for newer versions of Excel.
        case autoMin, autoMax
    }

    var kind: Kind
    /// A number, a reference or a formula.
    var value: String?

    static func standard(count: Int) -> [ColorScaleStop] {
        [ColorScaleStop(kind: .min)] + (count > 2 ? [ColorScaleStop(kind: .percentile, value: "50")] : []) + [ColorScaleStop(kind: .max)]
    }
}

extension ConditionalFormatRule {
    /// One for each color.
    var usedColorScaleStops: [ColorScaleStop] {
        let count = min(3, colorScaleColors.count)
        return colorScaleStops.flatMap { $0.count == count ? $0 : nil } ?? ColorScaleStop.standard(count: count)
    }
}
