import Foundation
import SwiftOfficeCore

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

/// Font and background colors are RGB hex strings, optionally prefixed with #.
public struct CellStyle: Hashable, Sendable, Codable {
    public enum Alignment: String, Sendable, Codable { case left, center, right }

    public var fontName: String?
    public var fontSize: Double?
    public var fontColor: String?
    public var backgroundColor: String?
    public var isBold: Bool
    public var isItalic: Bool
    public var isUnderlined: Bool
    public var wrapsText: Bool
    public var alignment: Alignment?
    public var numberFormat: String?

    public init(fontName: String? = nil, fontSize: Double? = nil, fontColor: String? = nil,
                backgroundColor: String? = nil, isBold: Bool = false, isItalic: Bool = false,
                isUnderlined: Bool = false, wrapsText: Bool = false, alignment: Alignment? = nil,
                numberFormat: String? = nil) {
        self.fontName = fontName
        self.fontSize = fontSize
        self.fontColor = fontColor
        self.backgroundColor = backgroundColor
        self.isBold = isBold
        self.isItalic = isItalic
        self.isUnderlined = isUnderlined
        self.wrapsText = wrapsText
        self.alignment = alignment
        self.numberFormat = numberFormat
    }
}

public struct Cell: Sendable, Hashable, Codable, ExpressibleByStringLiteral, ExpressibleByIntegerLiteral,
                    ExpressibleByFloatLiteral, ExpressibleByBooleanLiteral {
    /// For a formula, the last cached result, or .blank when no result is available.
    public var value: CellValue
    public var style: CellStyle
    /// Excel's invariant expression, without the leading equals sign. Never executed by SwiftOffice.
    public var formula: String?

    public init(_ value: CellValue = .blank, style: CellStyle = .init(), formula: String? = nil) {
        self.value = value
        self.style = style
        self.formula = formula.map { $0.hasPrefix("=") ? String($0.dropFirst()) : $0 }
    }

    public init(stringLiteral value: String) { self.init(.text(value)) }
    public init(integerLiteral value: Int) { self.init(.number(Double(value))) }
    public init(floatLiteral value: Double) { self.init(.number(value)) }
    public init(booleanLiteral value: Bool) { self.init(.boolean(value)) }
    public var displayText: String { SpreadsheetFormat.display(self) }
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
    /// Imported embedded objects, in worksheet drawing order. Original drawing parts survive cell edits.
    public internal(set) var drawings: [WorksheetDrawing] = []
    var sourcePath: String?

    enum CodingKeys: CodingKey {
        case name, cells, mergedRanges, columnWidths, rowHeights, hiddenRows, hiddenColumns, isHidden, drawings
    }

    public init(name: String, rows: [[Cell]] = []) {
        self.name = name
        cells = [:]
        mergedRanges = []
        columnWidths = [:]
        rowHeights = [:]
        hiddenRows = []
        hiddenColumns = []
        isHidden = false
        for (r, row) in rows.enumerated() {
            for (c, cell) in row.enumerated() {
                self[r + 1, c + 1] = cell
            }
        }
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
}

public struct Workbook: Sendable, Codable {
    public var sheets: [Worksheet]
    public var uses1904DateSystem: Bool
    var source: SpreadsheetSource?

    enum CodingKeys: CodingKey { case sheets, uses1904DateSystem }

    public init(sheets: [Worksheet] = [Worksheet(name: "Sheet1")], uses1904DateSystem: Bool = false) {
        self.sheets = sheets
        self.uses1904DateSystem = uses1904DateSystem
    }

    public init(contentsOf url: URL, limits: SecurityLimits = .standard) throws {
        try self.init(data: limits.readLocalFile(url), limits: limits)
    }

    public func write(to url: URL) throws {
        guard url.isFileURL else { throw OfficeError.ioError("Expected a local workbook URL") }
        try data().write(to: url, options: .atomic)
    }
}
