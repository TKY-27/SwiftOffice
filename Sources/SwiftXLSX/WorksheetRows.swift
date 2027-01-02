import Foundation
import SwiftOfficeCore

extension Worksheet {
    /// Writes a value, throwing for a bad address or a value Excel cannot store.
    public mutating func setCell(_ value: CellValue, at reference: String) throws {
        let address = try CellAddress(reference)
        try value.checkForInsertion(at: address)
        self[address] = Cell(value)
    }

    /// Appends values below the last stored row. A bad value or a row outside the grid leaves the sheet unchanged.
    public mutating func appendRowSafely(_ values: [CellValue]) throws {
        guard !values.isEmpty else { return }
        let row = nextRowIndex
        _ = try CellAddress(row: row, column: values.count)
        for (index, value) in values.enumerated() {
            try value.checkForInsertion(at: CellAddress(uncheckedRow: row, column: index + 1))
        }
        appendRow(values.map { Cell($0) })
    }

    /// Decodes nonempty rows by matching text headers to coding keys, including custom CodingKeys.
    /// Blank cells are nil for optional properties. Formula cells use their current result.
    public func decodeRows<T: Decodable>(_ type: T.Type, headerRow: Int = 1) throws -> [T] {
        _ = try CellAddress(row: headerRow, column: 1)
        var columns: [String: Int] = [:]
        for address in cells.keys.filter({ $0.row == headerRow }).sorted() {
            guard let value = cells[address]?.value, value != .blank else { continue }
            guard case .text(let key) = value, !key.isEmpty else {
                throw OfficeError.invalidCell("Expected a text header at \(address)")
            }
            guard columns.updateValue(address.column, forKey: key) == nil else {
                throw OfficeError.invalidCell("Duplicate header '\(key)' at \(address)")
            }
        }
        guard !columns.isEmpty else { throw OfficeError.invalidCell("Missing headers at A\(headerRow)") }
        let selected = Set(columns.values)
        var rows = Set<Int>()
        for (address, cell) in cells where address.row > headerRow && selected.contains(address.column) && cell.value != .blank {
            rows.insert(address.row)
        }
        return try rows.sorted().map { row in
            let decoder = WorksheetRowDecoder(row: row, columns: columns, cells: cells)
            do { return try T(from: decoder) } catch let error as OfficeError { throw error } catch {
                throw OfficeError.invalidCell("Cannot decode row \(row) of '\(name)' (\(error))")
            }
        }
    }

    /// Writes flat, keyed records over the rectangle starting at an A1 address. Columns follow the order in
    /// which keys are encoded. Missing fields clear the matching cells. Other cells stay in place.
    public mutating func insertRows<T: Encodable>(
        _ records: [T], startingAt reference: String = "A1", includeHeader: Bool = true
    ) throws {
        let start = try CellAddress(reference)
        guard !records.isEmpty else { return }
        let firstRow = start.row + (includeHeader ? 1 : 0)
        guard records.count <= CellAddress.maxRow - firstRow + 1 else {
            throw OfficeError.invalidArgument("The records at \(reference) exceed the worksheet row limit")
        }
        var columns: [String: Int] = [:]
        var updates: [CellAddress: Cell] = [:]
        for (offset, record) in records.enumerated() {
            let encoder = WorksheetRowEncoder()
            try record.encode(to: encoder)
            guard !encoder.invalidContainer else { throw OfficeError.invalidArgument("Expected flat, keyed records") }
            for (key, value) in encoder.fields {
                guard !key.isEmpty else { throw OfficeError.invalidArgument("A column name cannot be empty") }
                let column = columns[key] ?? start.column + columns.count
                let address = try CellAddress(row: firstRow + offset, column: column)
                if columns.updateValue(column, forKey: key) == nil, includeHeader {
                    let header = CellAddress(uncheckedRow: start.row, column: column)
                    try CellValue.text(key).checkForInsertion(at: header)
                    updates[header] = Cell(.text(key))
                }
                try value.checkForInsertion(at: address)
                if value != .blank { updates[address] = Cell(value) }
            }
        }
        guard !columns.isEmpty else { throw OfficeError.invalidArgument("The records have no columns") }
        let end = CellAddress(uncheckedRow: firstRow + records.count - 1, column: start.column + columns.count - 1)
        let range = CellRange(uncheckedStart: start, end: end)
        for address in cells.keys.filter({ range.contains($0) && updates[$0] == nil }) { self[address] = nil }
        for (address, cell) in updates { self[address] = cell }
    }
}

extension SpreadsheetFormat {
    package static func validDateSerial(_ date: Date, epoch1904: Bool, allowNegative: Bool = false) -> Double? {
        let value = serial(date, epoch1904: epoch1904)
        let maximum = ExcelDateEngine.maxSerial(use1904DateSystem: epoch1904)
        guard value.isFinite, allowNegative || value >= 0, value < Double(maximum + 1) else { return nil }
        return value
    }
}

private extension CellValue {
    func checkForInsertion(at address: CellAddress) throws {
        switch self {
        case .number(let number) where !number.isFinite:
            throw OfficeError.invalidCell("Non-finite number at \(address)")
        case .date(let date) where SpreadsheetFormat.validDateSerial(date, epoch1904: false) == nil:
            throw OfficeError.invalidCell("Date outside Excel's range at \(address)")
        case .text(let text) where text.utf16.count > 32_767:
            throw OfficeError.invalidCell("Text too long at \(address)")
        default: break
        }
    }
}

private struct WorksheetRowDecoder: Decoder {
    let row: Int
    let columns: [String: Int]
    let cells: [CellAddress: Cell]
    var codingPath: [any CodingKey] { [] }
    var userInfo: [CodingUserInfoKey: Any] { [:] }

    func container<Key: CodingKey>(keyedBy type: Key.Type) -> KeyedDecodingContainer<Key> {
        KeyedDecodingContainer(Fields<Key>(decoder: self))
    }

    func unkeyedContainer() throws -> any UnkeyedDecodingContainer {
        throw OfficeError.invalidCell("Expected a keyed record in row \(row)")
    }
    func singleValueContainer() throws -> any SingleValueDecodingContainer {
        throw OfficeError.invalidCell("Expected a record in row \(row)")
    }

    private struct Fields<Key: CodingKey>: KeyedDecodingContainerProtocol {
        let decoder: WorksheetRowDecoder
        var codingPath: [any CodingKey] { [] }
        var allKeys: [Key] { decoder.columns.keys.compactMap(Key.init(stringValue:)) }
        func contains(_ key: Key) -> Bool { decoder.columns[key.stringValue] != nil }
        func decodeNil(forKey key: Key) throws -> Bool { try field(key).decodeNil() }

        private func field(_ key: Key) throws -> WorksheetField {
            guard let column = decoder.columns[key.stringValue] else {
                throw OfficeError.invalidCell("Missing header '\(key.stringValue)' for row \(decoder.row)")
            }
            let address = CellAddress(uncheckedRow: decoder.row, column: column)
            return WorksheetField(address: address, key: key, value: decoder.cells[address]?.value ?? .blank)
        }

        func decode<T: Decodable>(_ type: T.Type, forKey key: Key) throws -> T {
            let input = try field(key)
            if let value = input.value as? T { return value }
            if case .date(let date) = input.value, let value = date as? T { return value }
            if case .error(let error) = input.value, let value = error as? T { return value }
            do { return try T(from: input) } catch {
                throw OfficeError.invalidCell("Cannot decode \(input.address) ('\(key.stringValue)') as \(T.self) (\(error))")
            }
        }

        func nestedContainer<K: CodingKey>(keyedBy type: K.Type, forKey key: Key) throws -> KeyedDecodingContainer<K> {
            try field(key).container(keyedBy: type)
        }
        func nestedUnkeyedContainer(forKey key: Key) throws -> any UnkeyedDecodingContainer { try field(key).unkeyedContainer() }
        func superDecoder() -> any Decoder { decoder }
        func superDecoder(forKey key: Key) throws -> any Decoder { try field(key) }
    }
}

private struct WorksheetField: Decoder, SingleValueDecodingContainer {
    let address: CellAddress
    let key: any CodingKey
    let value: CellValue
    var codingPath: [any CodingKey] { [key] }
    var userInfo: [CodingUserInfoKey: Any] { [:] }

    func container<Key: CodingKey>(keyedBy type: Key.Type) throws -> KeyedDecodingContainer<Key> {
        throw OfficeError.invalidCell("Nested record at \(address)")
    }
    func unkeyedContainer() throws -> any UnkeyedDecodingContainer { throw OfficeError.invalidCell("Array at \(address)") }
    func singleValueContainer() -> any SingleValueDecodingContainer { self }
    func decodeNil() -> Bool { value == .blank }

    func decode<T: Decodable>(_ type: T.Type) throws -> T {
        switch value {
        case .text(let text):
            if let result = text as? T { return result }
        case .boolean(let flag):
            if let result = flag as? T { return result }
        case .number(let number) where number.isFinite:
            if let result = number as? T { return result }
            if type == Float.self, let result = Float(number) as? T, Float(number).isFinite { return result }
            if let integer = type as? any FixedWidthInteger.Type, let result = integer.init(exactly: number) as? T { return result }
        default: break
        }
        throw DecodingError.typeMismatch(type, .init(codingPath: codingPath, debugDescription: "Incompatible cell value at \(address)"))
    }
}

/// A record has one keyed container. A field can also encode itself as a single scalar, e.g. a raw-value enum.
private final class WorksheetRowEncoder: Encoder, SingleValueEncodingContainer, UnkeyedEncodingContainer {
    var fields: [(String, CellValue)] = []
    var invalidContainer = false
    private var field: (any CodingKey)?
    var codingPath: [any CodingKey] { field.map { [$0] } ?? [] }
    var userInfo: [CodingUserInfoKey: Any] { [:] }
    var count: Int { fields.count }

    func container<Key: CodingKey>(keyedBy type: Key.Type) -> KeyedEncodingContainer<Key> {
        if field != nil { invalidContainer = true }
        return KeyedEncodingContainer(Fields<Key>(encoder: self))
    }

    func unkeyedContainer() -> any UnkeyedEncodingContainer { invalidContainer = true; return self }
    func singleValueContainer() -> any SingleValueEncodingContainer { self }
    func superEncoder() -> any Encoder { invalidContainer = true; return self }
    func nestedContainer<Key: CodingKey>(keyedBy type: Key.Type) -> KeyedEncodingContainer<Key> {
        invalidContainer = true
        return container(keyedBy: type)
    }
    func nestedUnkeyedContainer() -> any UnkeyedEncodingContainer { unkeyedContainer() }

    func encodeNil() throws {
        guard let field else { throw OfficeError.invalidArgument("Expected a keyed record") }
        fields.append((field.stringValue, .blank))
    }

    func encode<T: Encodable>(_ value: T) throws {
        guard let field, !invalidContainer else { throw OfficeError.invalidArgument("Expected a flat, keyed record") }
        let cell: CellValue
        switch value {
        case let value as CellValue: cell = value
        case let date as Date: cell = .date(date)
        case let error as ExcelError: cell = .error(error)
        case let flag as Bool: cell = .boolean(flag)
        case let text as String: cell = .text(text)
        case let number as any BinaryInteger:
            guard let exact = Double(exactly: number) else {
                throw OfficeError.invalidArgument("Integer in '\(field.stringValue)' loses precision as a spreadsheet number")
            }
            cell = .number(exact)
        case let number as any BinaryFloatingPoint: cell = .number(Double(number))
        default:
            try value.encode(to: self)
            return
        }
        fields.append((field.stringValue, cell))
    }

    private struct Fields<Key: CodingKey>: KeyedEncodingContainerProtocol {
        let encoder: WorksheetRowEncoder
        var codingPath: [any CodingKey] { encoder.codingPath }
        func encodeNil(forKey key: Key) { encoder.fields.append((key.stringValue, .blank)) }
        func encode<T: Encodable>(_ value: T, forKey key: Key) throws {
            guard encoder.field == nil else { throw OfficeError.invalidArgument("Nested record under '\(key.stringValue)'") }
            encoder.field = key
            defer { encoder.field = nil }
            try encoder.encode(value)
        }
        // Codable's concrete defaults omit nil keys, which would drop or reorder all-blank columns.
        func encodeIfPresent(_ value: Bool?, forKey key: Key) throws { try encode(value, forKey: key) }
        func encodeIfPresent(_ value: String?, forKey key: Key) throws { try encode(value, forKey: key) }
        func encodeIfPresent(_ value: Float?, forKey key: Key) throws { try encode(value, forKey: key) }
        func encodeIfPresent(_ value: Double?, forKey key: Key) throws { try encode(value, forKey: key) }
        func encodeIfPresent(_ value: Int?, forKey key: Key) throws { try encode(value, forKey: key) }
        func encodeIfPresent(_ value: Int8?, forKey key: Key) throws { try encode(value, forKey: key) }
        func encodeIfPresent(_ value: Int16?, forKey key: Key) throws { try encode(value, forKey: key) }
        func encodeIfPresent(_ value: Int32?, forKey key: Key) throws { try encode(value, forKey: key) }
        func encodeIfPresent(_ value: Int64?, forKey key: Key) throws { try encode(value, forKey: key) }
        func encodeIfPresent(_ value: UInt?, forKey key: Key) throws { try encode(value, forKey: key) }
        func encodeIfPresent(_ value: UInt8?, forKey key: Key) throws { try encode(value, forKey: key) }
        func encodeIfPresent(_ value: UInt16?, forKey key: Key) throws { try encode(value, forKey: key) }
        func encodeIfPresent(_ value: UInt32?, forKey key: Key) throws { try encode(value, forKey: key) }
        func encodeIfPresent(_ value: UInt64?, forKey key: Key) throws { try encode(value, forKey: key) }
        func encodeIfPresent<T: Encodable>(_ value: T?, forKey key: Key) throws {
            if let value { try encode(value, forKey: key) } else { encodeNil(forKey: key) }
        }
        func nestedContainer<K: CodingKey>(keyedBy type: K.Type, forKey key: Key) -> KeyedEncodingContainer<K> {
            encoder.nestedContainer(keyedBy: type)
        }
        func nestedUnkeyedContainer(forKey key: Key) -> any UnkeyedEncodingContainer { encoder.unkeyedContainer() }
        func superEncoder() -> any Encoder { encoder.superEncoder() }
        func superEncoder(forKey key: Key) -> any Encoder { encoder.superEncoder() }
    }
}
