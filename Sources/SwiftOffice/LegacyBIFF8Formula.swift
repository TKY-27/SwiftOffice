import Foundation
import SwiftXLSX

private enum FormulaFailure: Error { case unsupported }

private extension BinaryCursor {
    /// Reads 32-bit fields as signed, which fits `Int` on 32-bit WebAssembly. Oversized counts become negative.
    mutating func index(wide: Bool) throws -> Int {
        if wide { return Int(Int32(bitPattern: try readUInt32LE())) }
        return Int(try readUInt16LE())
    }

    mutating func characters(_ count: Int, wide: Bool) throws -> String {
        guard (0...8192).contains(count) else { throw FormulaFailure.unsupported }
        let unicode = wide ? 1 : try readUInt8()
        guard unicode <= 1 else { throw FormulaFailure.unsupported }
        if unicode == 0 {
            return String(decoding: try readSlice(count).map(UInt16.init), as: UTF16.self)
        }
        guard let text = String(data: try readSlice(count * 2), encoding: .utf16LittleEndian) else {
            throw FormulaFailure.unsupported
        }
        return text
    }
}

private struct ParsedFormula {
    let tokens: Data
    let extra: Data

    init(_ reader: inout BinaryCursor, wide: Bool, length: Int? = nil) throws {
        let count = try length ?? reader.index(wide: wide)
        guard (1...16384).contains(count) else { throw FormulaFailure.unsupported }
        tokens = try reader.readSlice(count)
        let size = wide ? try reader.index(wide: true) : reader.remaining
        guard (0...131072).contains(size) else { throw FormulaFailure.unsupported }
        extra = try reader.readSlice(size)
    }
}

// The XTI index addresses a supporting link, not the tab list. Never rebind an
// external link to a local tab merely because the sheet indices happen to fit.
struct BIFFFormulaBook {
    let wide: Bool
    var sheets: [String] = []
    private var links: [(book: Int, first: Int, last: Int)] = []
    private var books: [Int] = []
    private var addins: [Int: [String?]] = [:]
    private var names: [(name: String, scope: Int?, formula: ParsedFormula?)?] = []
    private(set) var globals: [String: String] = [:]
    private(set) var locals: [Int: [String: String]] = [:]

    init(wide: Bool) { self.wide = wide }

    mutating func record(_ id: Int, payload: Data) {
        var input = BinaryCursor(payload)
        switch (wide, id) {
        case (false, 0x1AE):
            let marker = try? BinaryCursor.uint16LE(payload, at: 2)
            books.append(marker == 0x0401 ? 357 : marker == 0x3A01 ? 667 : 355)
        case (true, 355), (true, 357), (true, 358), (true, 667):
            books.append(id)
        case (false, 0x17), (true, 362):
            guard let count = try? input.index(wide: wide), (0...input.remaining / (wide ? 12 : 6)).contains(count) else { return }
            for _ in 0..<count {
                guard let book = try? input.index(wide: wide), let first = try? input.index(wide: wide),
                      let last = try? input.index(wide: wide) else { return }
                links.append((book, first, last))
            }
        case (false, 0x18), (true, 39):
            let entry = try? readName(&input)
            names.append(entry)
        case (false, 0x23), (true, 577):
            guard books.last == 667 else { return }
            let value = try? readAddin(&input)
            addins[books.count - 1, default: []].append(value)
        default: break
        }
    }

    private func readAddin(_ input: inout BinaryCursor) throws -> String {
        if !wide { try input.skip(6) }
        let length = wide ? try input.index(wide: true) : Int(try input.readUInt8())
        return try identifier(input.characters(length, wide: wide))
    }

    private func identifier(_ value: String) throws -> String {
        guard let first = value.first, first.isLetter || first == "_" || first == "\\",
              value.utf16.count <= 255,
              value.allSatisfy({ $0.isLetter || $0.isNumber || "._\\".contains($0) }) else {
            throw FormulaFailure.unsupported
        }
        return value
    }

    private func readName(_ input: inout BinaryCursor) throws -> (String, Int?, ParsedFormula?) {
        let flags = try input.index(wide: wide)
        try input.skip(1)
        let scope: Int?, length: Int, count: Int?
        if wide {
            let index = try input.index(wide: true)
            scope = index == -1 ? nil : index
            length = try input.index(wide: true)
            count = nil
        } else {
            length = Int(try input.readUInt8())
            count = try input.index(wide: false)
            try input.skip(2)
            let index = try input.index(wide: false)
            scope = index == 0 ? nil : index - 1
            try input.skip(4)
        }
        let name = try identifier(input.characters(length, wide: wide))
        if name.uppercased().hasPrefix("_XLFN.") { return (name, nil, nil) }
        guard flags & 0x2E == 0 else { throw FormulaFailure.unsupported }
        return (name, scope, try ParsedFormula(&input, wide: wide, length: count))
    }

    mutating func resolveNames() {
        // `TAX2024` became a cell when sheets got more columns. Excel puts `_` before such a name, too.
        var taken = Set(names.compactMap { $0?.name.lowercased() })
        var renamed: [String: String] = [:]
        for index in names.indices {
            guard let name = names[index]?.name, Workbook.isReadAsCell(name) else { continue }
            let lower = name.lowercased()
            if renamed[lower] == nil {
                var free = "_" + name
                while !taken.insert(free.lowercased()).inserted { free = "_" + free }
                renamed[lower] = free
            }
            names[index]?.name = renamed[lower] ?? name
        }
        for case let entry? in names {
            guard let parsed = entry.formula, let text = try? render(parsed, at: nil) else { continue }
            if let scope = entry.scope { locals[scope, default: [:]][entry.name] = text } else { globals[entry.name] = text }
        }
    }

    fileprivate func name(_ index: Int, external: Int?) throws -> String {
        guard index > 0 else { throw FormulaFailure.unsupported }
        if let external {
            guard links.indices.contains(external), let list = addins[links[external].book],
                  list.indices.contains(index - 1), let name = list[index - 1] else { throw FormulaFailure.unsupported }
            return name
        }
        guard names.indices.contains(index - 1), let entry = names[index - 1] else { throw FormulaFailure.unsupported }
        if let scope = entry.scope {
            guard locals[scope]?[entry.name] != nil else { throw FormulaFailure.unsupported }
            return try qualifier(scope, scope) + entry.name
        }
        guard entry.formula == nil || globals[entry.name] != nil else { throw FormulaFailure.unsupported }
        return entry.name
    }

    fileprivate func sheet(_ index: Int) throws -> String {
        guard links.indices.contains(index) else { throw FormulaFailure.unsupported }
        let link = links[index]
        guard books.indices.contains(link.book), books[link.book] == 357 else { throw FormulaFailure.unsupported }
        return try qualifier(link.first, link.last)
    }

    private func qualifier(_ first: Int, _ last: Int) throws -> String {
        guard sheets.indices.contains(first), sheets.indices.contains(last), first <= last,
              sheets[first].utf16.count <= 31, sheets[last].utf16.count <= 31 else { throw FormulaFailure.unsupported }
        let text = first == last ? sheets[first] : sheets[first] + ":" + sheets[last]
        return "'" + text.replacingOccurrences(of: "'", with: "''") + "'!"
    }

    fileprivate func render(_ parsed: ParsedFormula, at address: CellAddress?, shared: Bool = false) throws -> String {
        var decoder = BIFFDecoder(
            book: self, address: address, shared: shared,
            input: BinaryCursor(parsed.tokens), extra: BinaryCursor(parsed.extra)
        )
        return try decoder.decode()
    }
}

struct BIFFFormulaSheet {
    let book: BIFFFormulaBook
    private var pending: CellAddress?
    private var groups: [CellAddress: (range: CellRange, formula: ParsedFormula, array: Bool)] = [:]

    private var remainingBytes: Int

    init(book: BIFFFormulaBook, byteLimit: Int) {
        self.book = book
        remainingBytes = byteLimit
    }

    // A small shared expression can expand into millions of distinct formula strings.
    private mutating func render(_ parsed: ParsedFormula, at address: CellAddress, shared: Bool = false) throws -> String {
        guard remainingBytes > 0 else { throw FormulaFailure.unsupported }
        let text = try book.render(parsed, at: address, shared: shared)
        guard text.utf8.count <= remainingBytes else { throw FormulaFailure.unsupported }
        remainingBytes -= text.utf8.count
        return text
    }

    mutating func cell(_ reader: inout BinaryCursor, row: Int, col: Int, sheet: inout Worksheet) {
        let address = CellAddress(uncheckedRow: row, column: col)
        pending = nil
        do {
            try reader.skip(book.wide ? 2 : 6)
            let parsed = try ParsedFormula(&reader, wide: book.wide)
            guard reader.remaining == 0 else { throw FormulaFailure.unsupported }
            if parsed.tokens.first == 1 {
                var token = BinaryCursor(parsed.tokens), extra = BinaryCursor(parsed.extra)
                try token.skip(1)
                let r = try token.index(wide: book.wide)
                let c = book.wide ? try extra.index(wide: true) : try token.index(wide: false)
                let anchor = try CellAddress(row: r + 1, column: c + 1)
                guard token.remaining == 0, extra.remaining == 0 else { throw FormulaFailure.unsupported }
                if anchor == address { pending = anchor }
                guard let group = groups[anchor], group.range.contains(address) else { throw FormulaFailure.unsupported }
                if group.array { return }
                sheet.cells[address]?.formula = try render(group.formula, at: address, shared: true)
            } else {
                sheet.cells[address]?.formula = try render(parsed, at: address)
            }
            sheet.cells[address]?.usesImplicitIntersection = true
        } catch {
            sheet.cells[address]?.lostLegacyFormula = true
        }
    }

    // The definition follows the anchor's formula record. Expand only actual PtgExp cells.
    mutating func group(_ payload: Data, array: Bool, sheet: inout Worksheet) {
        guard let anchor = pending else { return }
        pending = nil
        var input = BinaryCursor(payload)
        do {
            let r1 = try input.index(wide: book.wide), r2 = try input.index(wide: book.wide)
            let c1 = book.wide ? try input.index(wide: true) : Int(try input.readUInt8())
            let c2 = book.wide ? try input.index(wide: true) : Int(try input.readUInt8())
            let range = try CellRange(
                start: CellAddress(row: r1 + 1, column: c1 + 1), end: CellAddress(row: r2 + 1, column: c2 + 1)
            )
            guard range.contains(anchor), !array || range.start == anchor else { return }
            try input.skip(book.wide ? (array ? 1 : 0) : (array ? 6 : 2))
            let parsed = try ParsedFormula(&input, wide: book.wide)
            let text = try render(parsed, at: anchor, shared: !array)
            groups[anchor] = (range, parsed, array)
            sheet.cells[anchor]?.formula = text
            sheet.cells[anchor]?.lostLegacyFormula = false
            sheet.cells[anchor]?.usesImplicitIntersection = !array
            if array { sheet.cells[anchor]?.legacyArrayRange = range }
        } catch { return }
    }
}

// [MS-XLS] §2.5.198 and [MS-XLSB] §2.5.98. The stack is iterative, and both
// expression depth and emitted text are bounded before passing text to the AST parser.
private struct BIFFDecoder {
    let book: BIFFFormulaBook
    let address: CellAddress?
    let shared: Bool
    var input: BinaryCursor
    var extra: BinaryCursor
    var stack: [Term] = []

    struct Term {
        var text: String
        var precedence = 100
        var depth = 0
        var name = false

        func grouped(below level: Int) -> String {
            precedence < level ? "(" + text + ")" : text
        }
    }

    mutating func decode() throws -> String {
        while input.remaining > 0 {
            let raw = try input.readUInt8()
            guard raw < 0x80, stack.count < 1024 else { throw FormulaFailure.unsupported }
            let token = raw < 0x20 ? raw : (raw & 0x1F) | 0x20
            switch token {
            case 3...17: try binary(Int(token) - 3)
            case 18...21:
                let term = try pop()
                switch token {
                case 18, 19:
                    stack.append(Term(text: (token == 18 ? "+" : "-") + term.grouped(below: 70), precedence: 70, depth: term.depth + 1))
                case 20: stack.append(Term(text: term.grouped(below: 60) + "%", precedence: 60, depth: term.depth + 1))
                default: stack.append(Term(text: "(" + term.text + ")", depth: term.depth + 1))
                }
            case 0x16: stack.append(Term(text: ""))
            case 0x17:
                let length = book.wide ? try input.index(wide: false) : Int(try input.readUInt8())
                stack.append(Term(text: try Self.quoted(input.characters(length, wide: book.wide))))
            case 0x19: try attribute()
            case 0x1C: stack.append(Term(text: try Self.error(input.readUInt8())))
            case 0x1D: stack.append(Term(text: try Self.boolean(input.readUInt8())))
            case 0x1E: stack.append(Term(text: String(try input.readUInt16LE())))
            case 0x1F: stack.append(Term(text: try Self.number(input.readFloat64LE())))
            case 0x20:
                try input.skip(book.wide ? 14 : 7)
                let text = try array()
                stack.append(Term(text: text))
            case 0x21, 0x22:
                let count = token == 0x22 ? Int(try input.readUInt8()) : nil
                try function(id: input.index(wide: false), count: count)
            case 0x23, 0x39:
                let external = token == 0x39 ? try input.index(wide: false) : nil
                let text = try book.name(input.index(wide: true), external: external)
                stack.append(Term(text: text, name: true))
            case 0x24, 0x25, 0x2C, 0x2D, 0x3A, 0x3B:
                let text = try reference(token)
                stack.append(Term(text: text))
            case 0x26...0x29:
                try input.skip(token == 0x29 ? 2 : 6)
                if token == 0x26 {
                    let count = try extra.index(wide: book.wide)
                    guard (0...extra.remaining).contains(count) else { throw FormulaFailure.unsupported }
                    try extra.skip(count * (book.wide ? 16 : 8))
                }
            case 0x2A, 0x2B, 0x3C, 0x3D:
                let prefix = token >= 0x3C ? try book.sheet(input.index(wide: false)) : ""
                try input.skip((book.wide ? 6 : 4) * (token & 1 == 0 ? 1 : 2))
                stack.append(Term(text: prefix + "#REF!"))
            default: throw FormulaFailure.unsupported
            }
            if let top = stack.last, top.depth > 128 || top.text.utf8.count > 32768 { throw FormulaFailure.unsupported }
        }
        guard stack.count == 1, extra.remaining == 0 else { throw FormulaFailure.unsupported }
        let result = try pop()
        guard result.text.utf16.count <= 8192 else { throw FormulaFailure.unsupported }
        return result.text
    }

    private mutating func pop() throws -> Term {
        guard let term = stack.popLast(), !term.text.isEmpty else { throw FormulaFailure.unsupported }
        return term
    }

    private mutating func binary(_ index: Int) throws {
        let symbols = ["+", "-", "*", "/", "^", "&", "<", "<=", "=", ">=", ">", "<>", " ", ",", ":"]
        let precedence = [30, 30, 40, 40, 50, 20, 10, 10, 10, 10, 10, 10, 80, 75, 90][index]
        let right = try pop(), left = try pop()
        let text = left.grouped(below: precedence) + symbols[index] + right.grouped(below: precedence + 1)
        let union = index == 13
        stack.append(Term(text: union ? "(" + text + ")" : text, precedence: union ? 100 : precedence,
                          depth: max(left.depth, right.depth) + 1))
    }

    private mutating func attribute() throws {
        let kind = try input.readUInt8(), count = Int(try input.readUInt16LE())
        switch kind {
        case 4: try input.skip(2 * (count + 1))
        case 16: try function(id: 4, count: 1)
        case 1, 2, 8, 0x40, 0x41, 0x80: break
        default: throw FormulaFailure.unsupported
        }
    }

    private mutating func function(id: Int, count: Int?) throws {
        guard BIFFFunctions.names.indices.contains(id), book.wide || id <= 379,
              let arity = count ?? BIFFFunctions.arity[id], arity <= stack.count else { throw FormulaFailure.unsupported }
        var args = stack.suffix(arity)
        let name: String
        if id == 255 {
            guard let first = args.first, first.name else { throw FormulaFailure.unsupported }
            name = first.text
            args = args.dropFirst()
        } else {
            name = BIFFFunctions.names[id]
            guard !name.isEmpty else { throw FormulaFailure.unsupported }
        }
        let depth = (args.map(\.depth).max() ?? 0) + 1
        let text = name + "(" + args.map(\.text).joined(separator: ",") + ")"
        stack.removeLast(arity)
        stack.append(Term(text: text, depth: depth))
    }

    private mutating func reference(_ token: UInt8) throws -> String {
        let prefix = token >= 0x3A ? try book.sheet(input.index(wide: false)) : ""
        let relative = token == 0x2C || token == 0x2D
        guard !relative || shared else { throw FormulaFailure.unsupported }
        let row = try input.index(wide: book.wide)
        let last = token & 1 == 1 ? try input.index(wide: book.wide) : nil
        let col = try input.index(wide: false)
        let start = try coordinate(row, col, relative)
        guard let last else { return prefix + start }
        let lastCol = try input.index(wide: false)
        return try prefix + start + ":" + coordinate(last, lastCol, relative)
    }

    private func coordinate(_ row: Int, _ flags: Int, _ offset: Bool) throws -> String {
        let rows = book.wide ? 1048576 : 65536, cols = book.wide ? 16384 : 256
        let relativeRow = flags & 0x8000 != 0, relativeCol = flags & 0x4000 != 0
        let col = flags & 0x3FFF
        guard address != nil || (!relativeRow && !relativeCol),
              (0..<rows).contains(row) || (offset && relativeRow && (-rows..<0).contains(row)),
              col < cols || (offset && relativeCol && col >= 0x3F01) else { throw FormulaFailure.unsupported }
        let r = offset && relativeRow ? (row + rows + (address?.row ?? 1) - 1) % rows : row
        let c = offset && relativeCol ? (col + (address?.column ?? 1) - 1) % cols : col
        let letters = CellAddress.columnName(for: c + 1)
        return (relativeCol ? "" : "$") + letters + (relativeRow ? "" : "$") + String(r + 1)
    }

    private mutating func array() throws -> String {
        let rows: Int, cols: Int
        if book.wide {
            rows = try extra.index(wide: true)
            cols = try extra.index(wide: true)
        } else {
            cols = Int(try extra.readUInt8()) + 1
            rows = Int(try extra.readUInt16LE()) + 1
        }
        guard rows > 0, cols > 0, rows <= 4096 / cols else { throw FormulaFailure.unsupported }
        var result = "{"
        for idx in 0..<(rows * cols) {
            if idx > 0 { result += idx % cols == 0 ? ";" : "," }
            let kind = try extra.readUInt8()
            switch (book.wide, kind) {
            case (true, 0), (false, 1): result += try Self.number(extra.readFloat64LE())
            case (true, 1), (false, 2):
                let length = Int(try extra.readUInt16LE())
                result += try Self.quoted(extra.characters(length, wide: book.wide))
            case (true, 2), (false, 4):
                result += try Self.boolean(extra.readUInt8())
                if !book.wide { try extra.skip(7) }
            case (true, 4), (false, 16):
                result += try Self.error(extra.readUInt8())
                try extra.skip(book.wide ? 3 : 7)
            default: throw FormulaFailure.unsupported
            }
            guard result.utf8.count <= 32768 else { throw FormulaFailure.unsupported }
        }
        return result + "}"
    }

    private static func quoted(_ string: String) throws -> String {
        guard string.utf16.count <= 255, !string.contains("\0") else { throw FormulaFailure.unsupported }
        return "\"" + string.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    private static func number(_ value: Double) throws -> String {
        guard value.isFinite else { throw FormulaFailure.unsupported }
        return Int64(exactly: value).map(String.init) ?? String(value)
    }

    private static func boolean(_ byte: UInt8) throws -> String {
        guard byte <= 1 else { throw FormulaFailure.unsupported }
        return byte == 1 ? "TRUE" : "FALSE"
    }

    private static func error(_ byte: UInt8) throws -> String {
        guard [0, 7, 15, 23, 29, 36, 42, 43].contains(byte) else { throw FormulaFailure.unsupported }
        return BIFFSpec.excelError(for: byte).rawValue
    }
}
