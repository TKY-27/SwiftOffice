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
                columnAbsolute: colAbs,
                rowAbsolute: rowAbs
            )
        }
    }

    private struct A1StackBuffer16 {
        var lo: UInt64 = 0
        var hi: UInt64 = 0
    }

    public func formattedA1(columnAbsolute: Bool = false, rowAbsolute: Bool = false) -> String {
        var buf = A1StackBuffer16()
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
    case dashed
    case dotted
    case thick
    case double
    case hair
    case mediumDashed
    case dashDot
    case mediumDashDot
    case dashDotDot
    case mediumDashDotDot
    case slantDashDot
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
    public var diagonal: CellBorderEdge?
    public var diagonalUp: Bool
    public var diagonalDown: Bool

    public init(
        top: CellBorderEdge? = nil,
        bottom: CellBorderEdge? = nil,
        left: CellBorderEdge? = nil,
        right: CellBorderEdge? = nil,
        diagonal: CellBorderEdge? = nil,
        diagonalUp: Bool = false,
        diagonalDown: Bool = false
    ) {
        self.top = top
        self.bottom = bottom
        self.left = left
        self.right = right
        self.diagonal = diagonal
        self.diagonalUp = diagonalUp
        self.diagonalDown = diagonalDown
    }

    public static func all(_ style: CellBorderLineStyle = .thin, color: String? = nil) -> CellBorders {
        let edge = CellBorderEdge(style: style, color: color)
        return CellBorders(top: edge, bottom: edge, left: edge, right: edge)
    }

    public var isEmpty: Bool {
        top == nil && bottom == nil && left == nil && right == nil
            && diagonal == nil && !diagonalUp && !diagonalDown
    }
}

/// Unambiguous alias for `SwiftXLSX.CellBorders` when both `SwiftOfficeRender` and `SwiftXLSX` are imported.
public typealias ExcelCellBorders = CellBorders

/// ECMA-376 cell protection settings (`<protection locked="..." hidden="..."/>`).
public struct CellProtection: Sendable, Hashable, Codable {
    public var isLocked: Bool
    public var isHidden: Bool

    public init(isLocked: Bool = true, isHidden: Bool = false) {
        self.isLocked = isLocked
        self.isHidden = isHidden
    }
}

struct CellStyleFontSnapshot: Hashable, Sendable {
    let fontName: String?
    let fontSize: Double?
    let fontColor: String?
    let isBold: Bool
    let isItalic: Bool
    let isUnderlined: Bool
    let isStrikethrough: Bool
}

struct CellStyleAlignmentSnapshot: Hashable, Sendable {
    let alignment: CellStyle.Alignment?
    let verticalAlignment: CellStyle.VerticalAlignment?
    let wrapsText: Bool
    let shrinkToFit: Bool
    let indent: Int?
    let textRotation: Int?
}

struct CellStyleSnapshot: Hashable, Sendable {
    let font: CellStyleFontSnapshot
    let backgroundColor: String?
    let borders: CellBorders?
    let alignment: CellStyleAlignmentSnapshot
    let protection: CellProtection?
    let numberFormat: String?
}

struct StyleProvenance: Sendable {
    let xfIndex: Int
    let xfElement: SwiftOfficeCore.XMLElement
    let fontElement: SwiftOfficeCore.XMLElement?
    let fillElement: SwiftOfficeCore.XMLElement?
    let borderElement: SwiftOfficeCore.XMLElement?
    let baseline: CellStyleSnapshot
}

/// Font and background colors are RGB hex strings, optionally prefixed with #.
public struct CellStyle: Hashable, Sendable, Codable {
    public typealias Borders = CellBorders

    public enum Alignment: String, Sendable, Codable {
        case left, center, right, justify, fill, centerContinuous, distributed
    }

    public enum VerticalAlignment: String, Sendable, Codable {
        case top, center, bottom, justify, distributed
    }

    private enum CodingKeys: String, CodingKey {
        case fontName, fontSize, fontColor, backgroundColor
        case isBold, isItalic, isUnderlined, isStrikethrough
        case wrapsText, shrinkToFit, alignment, verticalAlignment
        case indent, textRotation, borders, protection, numberFormat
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
    public var protection: CellProtection?
    public var numberFormat: String?
    var sourceProvenance: StyleProvenance?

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
        protection: CellProtection? = nil,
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
        self.protection = protection
        self.numberFormat = numberFormat
        self.sourceProvenance = nil
    }

    var fontSnapshot: CellStyleFontSnapshot {
        CellStyleFontSnapshot(
            fontName: fontName, fontSize: fontSize, fontColor: fontColor,
            isBold: isBold, isItalic: isItalic,
            isUnderlined: isUnderlined, isStrikethrough: isStrikethrough
        )
    }

    var alignmentSnapshot: CellStyleAlignmentSnapshot {
        CellStyleAlignmentSnapshot(
            alignment: alignment, verticalAlignment: verticalAlignment,
            wrapsText: wrapsText, shrinkToFit: shrinkToFit,
            indent: indent, textRotation: textRotation
        )
    }

    var snapshot: CellStyleSnapshot {
        CellStyleSnapshot(
            font: fontSnapshot,
            backgroundColor: backgroundColor,
            borders: (borders?.isEmpty == true) ? nil : borders,
            alignment: alignmentSnapshot,
            protection: protection,
            numberFormat: numberFormat
        )
    }

    public static func == (lhs: CellStyle, rhs: CellStyle) -> Bool {
        lhs.snapshot == rhs.snapshot
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(snapshot)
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
