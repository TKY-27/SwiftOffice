import Foundation
@testable import SwiftOfficeCore

/// A value of the PDF syntax (ISO 32000-1, 7.3).
indirect enum PDFValue: Equatable {
    case null, bool(Bool), number(Double), name(String), string([UInt8]), reference(Int)
    case array([PDFValue]), dictionary([String: PDFValue])

    var number: Int? { if case .number(let value) = self { Int(value) } else { nil } }
    var name: String? { if case .name(let value) = self { value } else { nil } }
    var array: [PDFValue]? { if case .array(let value) = self { value } else { nil } }
    var dictionary: [String: PDFValue]? { if case .dictionary(let value) = self { value } else { nil } }
    var reference: Int? { if case .reference(let value) = self { value } else { nil } }
    /// The text of a string in UTF-16 or ASCII.
    var text: String? {
        guard case .string(let bytes) = self else { return nil }
        guard bytes.starts(with: [0xFE, 0xFF]) else { return String(decoding: bytes, as: UTF8.self) }
        return String(data: Data(bytes), encoding: .utf16)
    }
}

/// Reads a PDF through its cross-reference table, and knows nothing of the code that writes one.
struct PDFInspector {
    struct Failure: Error { let reason: String }

    let bytes: [UInt8]
    private(set) var objects: [Int: PDFValue] = [:]
    private(set) var streams: [Int: Data] = [:]
    private(set) var trailer: [String: PDFValue] = [:]

    init(_ data: Data) throws {
        bytes = Array(data)
        guard let tail = data.range(of: Data("startxref\n".utf8), options: .backwards) else { throw Failure(reason: "no startxref") }
        var scanner = PDFScanner(bytes, at: tail.upperBound - data.startIndex)
        guard let table = scanner.value()?.number else { throw Failure(reason: "no offset") }
        scanner = PDFScanner(bytes, at: table)
        guard scanner.keyword("xref"), scanner.value()?.number == 0, let count = scanner.value()?.number else {
            throw Failure(reason: "no table at \(table)")
        }
        scanner.skipSpace()
        for id in 0..<count {
            let entry = String(decoding: bytes[(scanner.position + id * 20)..<(scanner.position + id * 20 + 20)], as: UTF8.self)
            guard entry.hasSuffix(" n \n") else { continue }
            try readObject(id, at: Int(entry.prefix(10)) ?? -1)
        }
        scanner.position += count * 20
        guard scanner.keyword("trailer"), let dictionary = scanner.value()?.dictionary else { throw Failure(reason: "no trailer") }
        trailer = dictionary
    }

    private mutating func readObject(_ id: Int, at offset: Int) throws {
        var scanner = PDFScanner(bytes, at: offset)
        guard scanner.value()?.number == id, scanner.value()?.number == 0, scanner.keyword("obj"), let value = scanner.value() else {
            throw Failure(reason: "no object \(id) at \(offset)")
        }
        objects[id] = value
        if scanner.keyword("stream") {
            guard let length = value.dictionary?["Length"]?.number else { throw Failure(reason: "no length in \(id)") }
            let start = scanner.position + 1
            let raw = Data(bytes[start..<(start + length)])
            let isCompressed = value.dictionary?["Filter"] == .name("FlateDecode")
            streams[id] = isCompressed ? try Compression.zlibDecompress(raw, maxCompressionRatio: 10_000) : raw
            scanner.position = start + length
            guard scanner.keyword("endstream") else { throw Failure(reason: "wrong length in \(id)") }
        }
        guard scanner.keyword("endobj") else { throw Failure(reason: "no end of \(id)") }
    }

    /// The value behind references.
    func resolve(_ value: PDFValue?) -> PDFValue? { value.flatMap { $0.reference.map { objects[$0] } ?? $0 } }
    func dictionary(_ value: PDFValue?) -> [String: PDFValue] { resolve(value)?.dictionary ?? [:] }

    var catalog: [String: PDFValue] { dictionary(trailer["Root"]) }
    var info: [String: PDFValue] { dictionary(trailer["Info"]) }
    var pageIDs: [Int] { dictionary(catalog["Pages"])["Kids"]?.array?.compactMap(\.reference) ?? [] }
    var metadata: String { catalog["Metadata"]?.reference.flatMap { streams[$0] }.map { String(decoding: $0, as: UTF8.self) } ?? "" }

    func content(ofPage id: Int) -> [UInt8] {
        dictionary(.reference(id))["Contents"]?.reference.flatMap { streams[$0] }.map(Array.init) ?? []
    }

    /// Dictionaries with this `Type` or `Subtype`.
    func objects(_ key: String, _ name: String) -> [(id: Int, entries: [String: PDFValue])] {
        objects.sorted { $0.key < $1.key }.compactMap { id, value in
            value.dictionary.flatMap { $0[key] == .name(name) ? (id, $0) : nil }
        }
    }
}

/// Reads values and operators one after the other.
struct PDFScanner {
    private let bytes: [UInt8]
    var position: Int

    init(_ bytes: [UInt8], at position: Int = 0) { (self.bytes, self.position) = (bytes, position) }

    private static let space: Set<UInt8> = [0, 9, 10, 12, 13, 32]
    private static let delimiters: Set<UInt8> = Set("()<>[]{}/%".utf8)
    private func byte(_ offset: Int = 0) -> UInt8? { bytes.indices.contains(position + offset) ? bytes[position + offset] : nil }

    mutating func skipSpace() { while let next = byte(), Self.space.contains(next) { position += 1 } }

    private mutating func word() -> String {
        let start = position
        while let next = byte(), !Self.space.contains(next), !Self.delimiters.contains(next) { position += 1 }
        return String(decoding: bytes[start..<position], as: UTF8.self)
    }

    mutating func keyword(_ expected: String) -> Bool {
        let start = position
        skipSpace()
        if word() == expected { return true }
        position = start
        return false
    }

    /// An operator of a content stream.
    mutating func anyKeyword() -> String? {
        skipSpace()
        let word = word()
        return word.isEmpty ? nil : word
    }

    mutating func value() -> PDFValue? {
        skipSpace()
        switch byte() {
        case UInt8(ascii: "/"):
            position += 1
            return .name(word())
        case UInt8(ascii: "("): return literal()
        case UInt8(ascii: "<") where byte(1) == UInt8(ascii: "<"): return dictionary()
        case UInt8(ascii: "<"): return hex()
        case UInt8(ascii: "["):
            position += 1
            var items: [PDFValue] = []
            while let item = value() { items.append(item) }
            skipSpace()
            guard byte() == UInt8(ascii: "]") else { return nil }
            position += 1
            return .array(items)
        default: return numberOrKeyword()
        }
    }

    private mutating func numberOrKeyword() -> PDFValue? {
        let start = position
        let text = word()
        if let constant = ["true": PDFValue.bool(true), "false": .bool(false), "null": .null][text] { return constant }
        guard let number = Double(text) else {
            position = start
            return nil
        }
        // `12 0 R`
        let end = position
        if let id = Int(text), keyword("0"), keyword("R") { return .reference(id) }
        position = end
        return .number(number)
    }

    private mutating func dictionary() -> PDFValue? {
        position += 2
        var entries: [String: PDFValue] = [:]
        while case .name(let key)? = value() {
            guard let value = value() else { return nil }
            entries[key] = value
        }
        skipSpace()
        guard byte() == UInt8(ascii: ">"), byte(1) == UInt8(ascii: ">") else { return nil }
        position += 2
        return .dictionary(entries)
    }

    private mutating func hex() -> PDFValue? {
        position += 1
        var digits: [UInt8] = []
        while let next = byte(), next != UInt8(ascii: ">") {
            position += 1
            guard !Self.space.contains(next) else { continue }
            guard let digit = UInt8(String(UnicodeScalar(next)), radix: 16) else { return nil }
            digits.append(digit)
        }
        position += 1
        if digits.count % 2 == 1 { digits.append(0) }
        return .string(stride(from: 0, to: digits.count, by: 2).map { digits[$0] << 4 | digits[$0 + 1] })
    }

    private mutating func literal() -> PDFValue? {
        position += 1
        var (result, depth) = ([UInt8](), 1)
        while let next = byte() {
            position += 1
            switch next {
            case UInt8(ascii: "("): depth += 1
            case UInt8(ascii: ")"):
                depth -= 1
                if depth == 0 { return .string(result) }
            case UInt8(ascii: "\\"):
                guard let escaped = byte() else { return nil }
                position += 1
                if (48...55).contains(escaped) {
                    var code = Int(escaped - 48)
                    for _ in 0..<2 { if let digit = byte(), (48...55).contains(digit) { code = code * 8 + Int(digit - 48); position += 1 } }
                    result.append(UInt8(truncatingIfNeeded: code))
                } else {
                    result.append([UInt8(ascii: "n"): 10, UInt8(ascii: "r"): 13, UInt8(ascii: "t"): 9][escaped] ?? escaped)
                }
                continue
            default: break
            }
            result.append(next)
        }
        return nil
    }
}
