import Foundation
import SwiftOfficeCore

struct DefinedNameKey: Hashable, Sendable {
    let sheetNameLower: String?
    let nameLower: String
}

struct SpreadsheetSource: Sendable {
    let home: SpreadsheetImport
    var package: OPCPackage { home.package }
    let workbookPath: String
    let stylePath: String?
    let sharedStringsPath: String?
    let metadataPath: String?
    let themePalette: [String]
    var renames = SheetRenames()
    var originals: [String: Worksheet]
    var originalPivots: [ImportedPivot]
    let pivotCaches: [String: String]
    var originalNames: [String: String]
    let originalProperties: DocumentProperties
    let originalVariant: OfficePackageVariant
    /// Names that belong to chart sheets.
    var chartSheetNames: [(sheetName: String, element: SwiftOfficeCore.XMLElement)]
    let preservedDefinedNameElements: [DefinedNameKey: SwiftOfficeCore.XMLElement]
    let epoch1904: Bool
    let limits: SecurityLimits
    /// Every `<sheet>` tab in original order, so chartsheets, dialogsheets and macrosheets keep their position.
    var tabs: [WorkbookTab] = []
    @OnHeap var appearance = WorkbookAppearance()
}

extension SpreadsheetSource {
    /// The part that `sheet` was read from. `nil` for a sheet of another file, which can have a part of the same name.
    func path(of sheet: Worksheet) -> String? {
        sheet.home === home ? sheet.sourcePath : nil
    }

    func original(of sheet: Worksheet) -> Worksheet? {
        path(of: sheet).flatMap { originals[$0] }
    }
}

/// One `<sheet>` entry of `xl/workbook.xml`. Non-worksheet tabs keep their element (name, sheetId, r:id,
/// state) verbatim; their parts and relationships stay untouched in the source package.
enum WorkbookTab: Sendable {
    case worksheet(path: String)
    case preserved(SwiftOfficeCore.XMLElement)

    var isVisibleSheet: Bool {
        guard case .preserved(let node) = self, let id = node.attribute(localName: "id"), !id.isEmpty else { return false }
        return node[attribute: "state"] != "hidden" && node[attribute: "state"] != "veryHidden"
    }

    static func isPreservedRelationship(_ type: String) -> Bool {
        let lower = type.lowercased()
        return lower.hasSuffix("/chartsheet") || lower.hasSuffix("/dialogsheet") || lower.hasSuffix("macrosheet")
    }
}

enum SpreadsheetXML {
    static let namespace = "http://schemas.openxmlformats.org/spreadsheetml/2006/main"
    static let drawingNamespace = "http://schemas.openxmlformats.org/drawingml/2006/spreadsheetDrawing"
    static let dynamicArrayNamespace = "http://schemas.microsoft.com/office/spreadsheetml/2017/dynamicarray"
    static let content = "application/vnd.openxmlformats-officedocument.spreadsheetml."

    /// Visits every shared string without retaining the table. Returns the root without its streamed items.
    ///
    /// Items are detached from the namespaces of their root, because a save writes them to a new one.
    static func forEachSharedString(
        _ package: OPCPackage,
        _ path: String,
        _ limits: SecurityLimits,
        _ body: (SwiftOfficeCore.XMLElement) throws -> Void
    ) throws -> SwiftOfficeCore.XMLElement? {
        var isEmpty = true
        // The root is complete only after the last item, so a part that uses prefixes is read once more for it.
        var namespaces: SwiftOfficeCore.XMLElement?
        func readNamespaces() throws -> SwiftOfficeCore.XMLElement? {
            if namespaces == nil { namespaces = try streamPart(package, path, limits, element: "si", in: ["sst"]) { _ in } }
            return namespaces
        }
        let root = try streamPart(package, path, limits, element: "si", in: ["sst"]) { item in
            isEmpty = false
            try body(item.detached(from: readNamespaces()))
        }
        guard let root else { return nil }
        guard root.localName == "sst" else { throw OfficeError.invalidWorkbook("The shared strings part has other content") }
        // Some early producers name the items <sstItem>.
        if isEmpty { try root.children(localName: "sstItem").forEach { try body($0.detached(from: root)) } }
        return root
    }

    static func trimmedValue(_ raw: String) -> String {
        var copy = raw
        let needsTrim = copy.withUTF8 { buf -> Bool in
            // buf.first and buf.last are bounds-checked optionals returning nil on empty buffers.
            guard let first = buf.first, let last = buf.last else { return false }
            return first <= 0x20 || first >= 0x80 || last <= 0x20 || last >= 0x80
        }
        guard needsTrim else { return raw }
        if raw.first?.isWhitespace == true || raw.last?.isWhitespace == true {
            return raw.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return raw
    }

    @inline(__always)
    static func numericValue(_ value: String, dateFormat: ParsedFormat?, epoch1904: Bool) -> CellValue? {
        guard !value.isEmpty else { return .blank }
        guard let number = Double(value), number.isFinite else { return nil }
        if dateFormat?.isCalendarDate(number) == true, let date = SpreadsheetFormat.date(number, epoch1904: epoch1904) {
            return .date(date)
        }
        return .number(number)
    }

    /// A missing formula cache is blank. An explicit empty string is a saved result.
    static func scalar(_ type: String, _ raw: String?, dateFormat: ParsedFormat?, epoch1904: Bool) -> CellValue? {
        guard let raw else {
            switch type {
            case "n", "b", "d", "e", "str": return .blank
            default: return nil
            }
        }
        if type == "str" { return .text(unescape(raw)) }
        let value = trimmedValue(raw)
        switch type {
        case "n": return numericValue(value, dateFormat: dateFormat, epoch1904: epoch1904)
        case "b":
            switch value.lowercased() {
            case "0", "false": return .boolean(false)
            case "1", "true": return .boolean(true)
            default: return nil
            }
        case "d": return ExcelDateEngine.parseISO8601Date(value).map(CellValue.date)
        case "e": return .error(ExcelError(cellText: value))
        default: return nil
        }
    }

    static func flag(_ value: String?) -> Bool {
        guard let value else { return false }
        if value == "1" { return true }
        return value.caseInsensitiveCompare("true") == .orderedSame
    }

    static func part(
        _ package: OPCPackage,
        _ path: String,
        _ limits: SecurityLimits
    ) throws -> SwiftOfficeCore.XMLElement {
        guard let doc = try package.xmlPart(path, limits: limits) else { throw OfficeError.missingPart(path) }
        return doc.root
    }

    /// Reads a part whose row-like `element` children are handed to `body` one at a time instead of being retained.
    static func streamPart(
        _ package: OPCPackage,
        _ path: String,
        _ limits: SecurityLimits,
        element: String,
        in parent: [String],
        _ body: (SwiftOfficeCore.XMLElement) throws -> Void
    ) throws -> SwiftOfficeCore.XMLElement? {
        guard let data = try package.partData(path, limits: limits) else { return nil }
        return try streamData(
            data, package: package, path: path, limits: limits, element: element, in: parent, body
        )
    }

    static func streamData(
        _ data: Data,
        package: OPCPackage,
        path: String,
        limits: SecurityLimits,
        element: String,
        in parent: [String],
        _ body: (SwiftOfficeCore.XMLElement) throws -> Void
    ) throws -> SwiftOfficeCore.XMLElement {
        var failure: (any Error)?
        do {
            return try package.xmlPart(
                data: data, path: path, limits: limits, streaming: element, in: parent
            ) { (node: SwiftOfficeCore.XMLElement) throws(OfficeError) in
                do {
                    try body(node)
                } catch {
                    failure = error
                    throw (error as? OfficeError) ?? .damaged("Invalid <\(element)>", part: path)
                }
            }.root
        } catch {
            throw failure ?? error
        }
    }

    /// Charges one streamed item to the workbook's memory budget. Streamed items no longer count toward
    /// `maxXMLNodeCount` together, so a small file with millions of tiny items must be stopped here.
    static func chargeMemory(_ textBytes: Int, to remaining: inout Int) throws(OfficeError) {
        // Approximate size of one cell or string with its dictionary or array slot.
        remaining -= 128 + textBytes
        guard remaining >= 0 else { throw .limitExceeded("Workbook contents exceed the memory budget") }
    }

    static func path(_ relationship: OPCRelationship, from source: String) throws(OfficeError) -> String {
        guard !relationship.isExternal, !relationship.target.contains("://") else {
            throw OfficeError.invalidWorkbook("Expected an internal part for \(relationship.id)")
        }
        return OPCPackage.resolveTarget(relationship.target, relativeTo: source)
    }

    static func richString(_ element: SwiftOfficeCore.XMLElement) -> String {
        richStringWithPhonetic(element).text
    }

    static func richStringWithPhonetic(_ element: SwiftOfficeCore.XMLElement) -> (text: String, phonetic: String?) {
        var rawBase = ""
        var phoneticRuns: [(sb: Int?, eb: Int?, text: String)] = []

        for node in element.elementChildren {
            if node.localName == "t" {
                rawBase += node.textContent
            } else if node.localName == "r" {
                rawBase += node.firstChild(localName: "t")?.textContent ?? ""
            } else if node.localName == "rPh" {
                let sb = node[attribute: "sb"].flatMap(Int.init)
                let eb = node[attribute: "eb"].flatMap(Int.init)
                let pText = unescape(node.firstChild(localName: "t")?.textContent ?? "")
                phoneticRuns.append((sb, eb, pText))
            }
        }

        let base = unescape(rawBase)
        guard !phoneticRuns.isEmpty else {
            return (base, nil)
        }

        let baseUTF16 = Array(base.utf16)
        var allValidSpans = true
        var prevEnd = 0
        for run in phoneticRuns {
            guard let sb = run.sb, let eb = run.eb,
                  sb >= prevEnd, eb >= sb, eb <= baseUTF16.count else {
                allValidSpans = false
                break
            }
            prevEnd = eb
        }

        if allValidSpans {
            var outUTF16: [UInt16] = []
            outUTF16.reserveCapacity(baseUTF16.count * 2)
            var cursor = 0
            for run in phoneticRuns {
                if let sb = run.sb, let eb = run.eb {
                    if cursor < sb {
                        outUTF16.append(contentsOf: baseUTF16[cursor..<sb])
                    }
                    outUTF16.append(contentsOf: run.text.utf16)
                    cursor = eb
                }
            }
            if cursor < baseUTF16.count {
                outUTF16.append(contentsOf: baseUTF16[cursor..<baseUTF16.count])
            }
            return (base, String(decoding: outUTF16, as: UTF16.self))
        }

        let concatenated = phoneticRuns.map(\.text).joined()
        return (base, concatenated.isEmpty ? nil : concatenated)
    }

    static func needsPreserveSpace(_ text: String) -> Bool {
        guard !text.isEmpty else { return false }
        if let first = text.unicodeScalars.first, first == " " || first == "\t" || first == "\n" || first == "\r" {
            return true
        }
        if let last = text.unicodeScalars.last, last == " " || last == "\t" || last == "\n" || last == "\r" {
            return true
        }
        return text.utf8.contains { $0 == 10 || $0 == 13 || $0 == 9 }
    }

    // SpreadsheetML uses literal _xHHHH_ escapes for characters XML cannot represent.
    static func unescape(_ text: String) -> String {
        var copy = text
        let hasEscapePrefix = copy.withUTF8 { buf -> Bool in
            // buf.count >= 7 ensures limit = buf.count - 6 >= 1 and i + 1 < buf.count for all i < limit.
            guard buf.count >= 7 else { return false }
            let limit = buf.count - 6
            var i = 0
            while i < limit {
                if buf[i] == 0x5F && buf[i + 1] == 0x78 { return true }
                i += 1
            }
            return false
        }
        guard hasEscapePrefix else { return text }
        var utf16 = [UInt16]()
        utf16.reserveCapacity(text.utf16.count)
        var input = text.utf16[...]
        while !input.isEmpty {
            let token = input.prefix(7)
            if token.count == 7, token.first == 95, token.dropFirst().first == 120, token.last == 95,
               let scalar = UInt16(String(decoding: token.dropFirst(2).dropLast(), as: UTF16.self), radix: 16) {
                utf16.append(scalar)
                input = input.dropFirst(7)
            } else {
                utf16.append(input.removeFirst())
            }
        }
        return String(decoding: utf16, as: UTF16.self)
    }

    static func escape(_ text: String) -> String {
        if !text.utf8.contains(where: { $0 < 32 || $0 == 95 || $0 >= 128 }) { return text }
        let scalars = Array(text.unicodeScalars)
        var result = ""
        result.reserveCapacity(scalars.count + 8)
        var i = 0
        while i < scalars.count {
            let s = scalars[i]
            if s.value == 95 && i + 6 < scalars.count &&
               scalars[i + 1].value == 120 &&
               isASCIIHex(scalars[i + 2].value) &&
               isASCIIHex(scalars[i + 3].value) &&
               isASCIIHex(scalars[i + 4].value) &&
               isASCIIHex(scalars[i + 5].value) &&
               scalars[i + 6].value == 95 {
                result += "_x005F_"
                i += 1
                continue
            }
            if s.value == 13 || !XMLWriter.isValidXMLScalar(s.value) {
                let hex = String(s.value, radix: 16, uppercase: true)
                let pad = max(0, 4 - hex.count)
                result += "_x" + String(repeating: "0", count: pad) + hex + "_"
            } else {
                result.unicodeScalars.append(s)
            }
            i += 1
        }
        return result
    }

    /// Excel writes line breaks in attributes this way, too.
    static func escapeAttribute(_ text: String) -> String {
        escape(text).replacingOccurrences(of: "\n", with: "_x000a_")
    }

    private static func isASCIIHex(_ v: UInt32) -> Bool {
        (v >= 48 && v <= 57) || (v >= 65 && v <= 70) || (v >= 97 && v <= 102)
    }

    /// Parse space-separated `sqref` attribute into `[CellRange]` (accepting both `A1:B5` and single-cell `A1`).
    static func parseSqref(_ raw: String?) -> [CellRange] {
        guard let raw, !raw.isEmpty else { return [] }
        var ranges: [CellRange] = []
        for token in raw.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\n" || $0 == "\r" }) {
            let part = String(token)
            if let r = try? CellRange(part) {
                ranges.append(r)
            } else if let a = try? CellAddress(part) {
                ranges.append(CellRange(uncheckedStart: a, end: a))
            }
        }
        return ranges
    }

    static func formatSqref(_ ranges: [CellRange]) -> String {
        ranges.map { r in
            let norm = r.normalized
            return norm.start == norm.end ? norm.start.description : norm.description
        }.joined(separator: " ")
    }

    /// Translate relative A1 cell, column-range (`A:C`), and row-range (`1:5`) references in a shared formula
    /// from `anchor` to `target`, skipping string literals, quoted sheet names, and `[...]` structured references.
    static func shiftSharedFormula(_ formula: String, from anchor: CellAddress, to target: CellAddress) -> String {
        let dRow = target.row - anchor.row
        let dCol = target.column - anchor.column
        guard dRow != 0 || dCol != 0 else { return formula }
        // Bytes are much faster than characters, and a small file can ask for a gigabyte of shifted formulas.
        let chars = Array(formula.utf8)
        let n = chars.count
        var out: [UInt8] = []
        out.reserveCapacity(n + 8)
        var i = 0
        // Where the text begins that stays as it is. It is copied in one piece.
        var kept = 0

        while i < n {
            let ch = chars[i]
            if ch == UInt8(ascii: "\"") || ch == UInt8(ascii: "'") || ch == UInt8(ascii: "[") {
                out += chars[kept..<i]
                i = consumeProtectedToken(chars, from: i, into: &out) ?? n
                kept = i
            } else if ch == UInt8(ascii: "$") || ch.isASCIIDigit || ch.isASCIILetter, !isIdentifierPreceding(chars, before: i),
                      let (shifted, nextIdx) = tryShiftReference(chars, from: i, dRow: dRow, dCol: dCol) {
                out += chars[kept..<i]
                out += shifted.utf8
                i = nextIdx
                kept = i
            } else {
                i += 1
            }
        }
        out += chars[kept...]
        return String(decoding: out, as: UTF8.self)
    }

    private static func isIdentifierPreceding(_ chars: [UInt8], before index: Int) -> Bool {
        guard index > 0 else { return false }
        let p = chars[index - 1]
        // `A1:.A9` leaves out the blank cells at the end.
        if p == UInt8(ascii: "."), index > 1, chars[index - 2] == UInt8(ascii: ":") { return false }
        return p.isNamePart || p == UInt8(ascii: "_") || p == UInt8(ascii: ".") || p == UInt8(ascii: "\\") || p == UInt8(ascii: "?")
    }

    /// The position after `:`, `.:`, `:.` or `.:.` between two references.
    private static func endOfColon(_ chars: [UInt8], at start: Int) -> Int? {
        let dot = UInt8(ascii: "."), colon = UInt8(ascii: ":")
        var index = start
        if index + 1 < chars.count, chars[index] == dot, chars[index + 1] == colon { index += 1 }
        guard index < chars.count, chars[index] == colon else { return nil }
        index += 1
        return index < chars.count && chars[index] == dot ? index + 1 : index
    }

    private static func consumeProtectedToken(
        _ chars: [UInt8],
        from start: Int,
        into out: inout [UInt8]
    ) -> Int? {
        let n = chars.count
        let ch = chars[start]
        if ch == UInt8(ascii: "\"") || ch == UInt8(ascii: "'") {
            let quote = ch
            var i = start + 1
            out.append(quote)
            while i < n {
                out.append(chars[i])
                if chars[i] == quote {
                    if i + 1 < n && chars[i + 1] == quote {
                        out.append(chars[i + 1])
                        i += 2
                        continue
                    }
                    return i + 1
                }
                i += 1
            }
            return n
        }
        if ch == UInt8(ascii: "[") {
            var i = start
            var depth = 0
            while i < n {
                let c = chars[i]
                if c == UInt8(ascii: "'") && i + 1 < n {
                    out.append(c)
                    out.append(chars[i + 1])
                    i += 2
                    continue
                }
                out.append(c)
                if c == UInt8(ascii: "[") {
                    depth += 1
                } else if c == UInt8(ascii: "]") {
                    depth -= 1
                    if depth <= 0 { return i + 1 }
                }
                i += 1
            }
            return n
        }
        return nil
    }

    private static func tryShiftReference(
        _ chars: [UInt8],
        from start: Int,
        dRow: Int,
        dCol: Int
    ) -> (String, Int)? {
        let ch = chars[start]
        if ch == UInt8(ascii: "$") || ch.isASCIIDigit {
            if let hit = tryShiftRowRange(chars, from: start, dRow: dRow) {
                return hit
            }
        }
        if ch == UInt8(ascii: "$") || ch.isASCIILetter {
            if let hit = tryShiftColumnRange(chars, from: start, dCol: dCol) {
                return hit
            }
            if let hit = tryShiftSingleCell(chars, from: start, dRow: dRow, dCol: dCol) {
                return hit
            }
        }
        return nil
    }

    private static func tryShiftSingleCell(
        _ chars: [UInt8],
        from start: Int,
        dRow: Int,
        dCol: Int
    ) -> (String, Int)? {
        let n = chars.count
        var j = start
        var colAbs = false
        if chars[j] == UInt8(ascii: "$") { colAbs = true; j += 1 }
        let colStart = j
        while j < n && chars[j].isASCIILetter { j += 1 }
        guard (1...3).contains(j - colStart), j < n else { return nil }

        var rowAbs = false
        let beforeRowDollar = j
        if chars[j] == UInt8(ascii: "$") { rowAbs = true; j += 1 }
        let rowStart = j
        while j < n && chars[j].isASCIIDigit { j += 1 }
        guard j > rowStart, chars[rowStart] != UInt8(ascii: "0") else { return nil }
        if j < n, endOfColon(chars, at: j) == nil {
            let nc = chars[j]
            if nc.isNamePart || nc == UInt8(ascii: "_") || nc == UInt8(ascii: ".")
                || nc == UInt8(ascii: "(") || nc == UInt8(ascii: "!") || nc == UInt8(ascii: "[") {
                return nil
            }
        }
        let colSub = Substring(text(chars[colStart..<beforeRowDollar]))
        guard let colIdx = CellAddress.columnIndex(from: colSub),
              let rowIdx = Int(text(chars[rowStart..<j])),
              (1...CellAddress.maxRow).contains(rowIdx) else {
            return nil
        }
        let newCol = colAbs ? colIdx : colIdx + dCol
        let newRow = rowAbs ? rowIdx : rowIdx + dRow
        guard (1...CellAddress.maxColumn).contains(newCol),
              (1...CellAddress.maxRow).contains(newRow) else {
            return ("#REF!", j)
        }
        let shifted = CellAddress(uncheckedRow: newRow, column: newCol)
        return (shifted.formattedA1(isColumnAbsolute: colAbs, isRowAbsolute: rowAbs), j)
    }

    private static func tryShiftColumnRange(_ chars: [UInt8], from start: Int, dCol: Int) -> (String, Int)? {
        let n = chars.count
        var j = start
        var abs1 = false
        if j < n && chars[j] == UInt8(ascii: "$") { abs1 = true; j += 1 }
        let c1Start = j
        while j < n && chars[j].isASCIILetter { j += 1 }
        guard (1...3).contains(j - c1Start), let afterColon = endOfColon(chars, at: j) else { return nil }
        let c1End = j
        j = afterColon
        var abs2 = false
        if j < n && chars[j] == UInt8(ascii: "$") { abs2 = true; j += 1 }
        let c2Start = j
        while j < n && chars[j].isASCIILetter { j += 1 }
        guard (1...3).contains(j - c2Start) else { return nil }
        if j < n {
            let nc = chars[j]
            if nc.isNamePart || nc == UInt8(ascii: "_") || nc == UInt8(ascii: "$")
                || nc == UInt8(ascii: "!") || nc == UInt8(ascii: "(") || nc == UInt8(ascii: "[") {
                return nil
            }
        }
        guard let col1 = CellAddress.columnIndex(from: Substring(text(chars[c1Start..<c1End]))),
              let col2 = CellAddress.columnIndex(from: Substring(text(chars[c2Start..<j]))) else {
            return nil
        }
        let nc1 = abs1 ? col1 : col1 + dCol
        let nc2 = abs2 ? col2 : col2 + dCol
        guard (1...CellAddress.maxColumn).contains(nc1), (1...CellAddress.maxColumn).contains(nc2) else {
            return ("#REF!", j)
        }
        let s1 = (abs1 ? "$" : "") + CellAddress.columnName(for: nc1)
        let s2 = (abs2 ? "$" : "") + CellAddress.columnName(for: nc2)
        return (s1 + text(chars[c1End..<afterColon]) + s2, j)
    }

    private static func tryShiftRowRange(_ chars: [UInt8], from start: Int, dRow: Int) -> (String, Int)? {
        let n = chars.count
        var j = start
        var abs1 = false
        if j < n && chars[j] == UInt8(ascii: "$") { abs1 = true; j += 1 }
        let r1Start = j
        while j < n && chars[j].isASCIIDigit { j += 1 }
        guard j > r1Start, chars[r1Start] != UInt8(ascii: "0"), let afterColon = endOfColon(chars, at: j) else { return nil }
        let r1End = j
        j = afterColon
        var abs2 = false
        if j < n && chars[j] == UInt8(ascii: "$") { abs2 = true; j += 1 }
        let r2Start = j
        while j < n && chars[j].isASCIIDigit { j += 1 }
        guard j > r2Start, chars[r2Start] != UInt8(ascii: "0") else { return nil }
        if j < n {
            let nc = chars[j]
            if nc.isNamePart || nc == UInt8(ascii: "_") || nc == UInt8(ascii: ".") || nc == UInt8(ascii: "!") {
                return nil
            }
        }
        guard let row1 = Int(text(chars[r1Start..<r1End])),
              let row2 = Int(text(chars[r2Start..<j])),
              (1...CellAddress.maxRow).contains(row1), (1...CellAddress.maxRow).contains(row2) else {
            return nil
        }
        let nr1 = abs1 ? row1 : row1 + dRow
        let nr2 = abs2 ? row2 : row2 + dRow
        guard (1...CellAddress.maxRow).contains(nr1), (1...CellAddress.maxRow).contains(nr2) else {
            return ("#REF!", j)
        }
        let s1 = (abs1 ? "$" : "") + String(nr1)
        let s2 = (abs2 ? "$" : "") + String(nr2)
        return (s1 + text(chars[r1End..<afterColon]) + s2, j)
    }

    private static func text(_ bytes: ArraySlice<UInt8>) -> String { String(decoding: bytes, as: UTF8.self) }
}

private extension UInt8 {
    var isASCIILetter: Bool { (0x61...0x7A).contains(self | 0x20) }
    var isASCIIDigit: Bool { (0x30...0x39).contains(self) }
    /// Outside of quotes, everything beyond ASCII belongs to a name.
    var isNamePart: Bool { self >= 0x80 || isASCIILetter || isASCIIDigit }
}

extension Workbook {
    private struct LoadedWorkbookResources {
        let stylePath: String?
        let sharedStringsPath: String?
        let metadataPath: String?
        let themePalette: [String]
        let home: SpreadsheetImport
        let styles: [CellStyle]
        let dateFormats: [ParsedFormat?]
        let dxfStyles: [CellStyle]
        let strings: [String]
        let phonetics: [Int: String]
        let richSIs: [Int: SwiftOfficeCore.XMLElement]
        let appearance: WorkbookAppearance
        let dynamicArrayCMIndices: Set<Int>
        let richErrors: [Int: RichError]
        let relsByID: [String: OPCRelationship]
    }

    /// Opens the content of a workbook file. See `init(contentsOf:password:limits:allowMacros:)` for formats and
    /// errors.
    public init(
        data: Data,
        password: String? = nil,
        limits: SecurityLimits = .standard,
        allowMacros: Bool = false
    ) throws {
        try self.init(
            package: OPCPackage(data: OOXMLCrypto.open(data, password: password, limits: limits), limits: limits),
            limits: limits,
            allowMacros: allowMacros
        )
    }

    package init(
        package: OPCPackage,
        limits: SecurityLimits,
        allowMacros: Bool = true
    ) throws(OfficeError) {
        do {
            try self.init(reading: package, limits: limits, allowMacros: allowMacros)
        } catch let error as OfficeError {
            throw error
        } catch {
            throw .damaged(String(describing: error))
        }
    }

    private init(reading package: OPCPackage, limits: SecurityLimits, allowMacros: Bool) throws {
        let meter = ReadMeter(limits: limits)
        defer { withExtendedLifetime(meter) {} }
        let package = package.metered(by: meter)
        let format = try package.officeFormat(allowMacros: allowMacros)
        guard format == .spreadsheet else { throw OfficeError.wrongFileType("Expected a workbook, found \(format.rawValue)") }
        self.variant = (try? package.officeVariant()) ?? .xlsx
        guard let main = package.relationships(for: "/").first(where: { $0.type.hasSuffix("/officeDocument") })
        else { throw OfficeError.missingPart("officeDocument") }
        let path = try SpreadsheetXML.path(main, from: "/")
        let root = try SpreadsheetXML.part(package, path, limits)
        guard root.localName == "workbook", let list = root.firstChild(localName: "sheets") else {
            throw OfficeError.invalidWorkbook("Expected SpreadsheetML workbook and sheets")
        }
        let epoch1904 = SpreadsheetXML.flag(root.firstChild(localName: "workbookPr")?[attribute: "date1904"])
        uses1904DateSystem = epoch1904
        let extensions = root.firstChild(localName: "extLst")?.children(localName: "ext") ?? []
        let version = extensions.lazy.compactMap { $0.firstChild(localName: "version")?[attribute: "setVersion"] }.first
        if let version, let number = Int(version) { countsCodePoints = number >= 2 }
        if let precision = root.firstChild(localName: "calcPr")?[attribute: "fullPrecision"] {
            precisionAsShown = !SpreadsheetXML.flag(precision)
        }
        properties = (try? package.readDocumentProperties(limits: limits)) ?? .init()
        iteration = Self.iterationOptions(root)
        definedNames = [:]
        pivotTables = []

        var remaining = limits.maxTotalUncompressedSize
        let resources = try Self.loadWorkbookResources(
            package: package, workbookPath: path, limits: limits, remaining: &remaining
        )
        var (loadedSheets, originals, drawingIDs, tabs) = try Self.loadWorksheetsAndDrawings(
            sheetNodes: list.children(localName: "sheet"),
            workbookPath: path,
            package: package,
            resources: resources,
            epoch1904: epoch1904,
            allowMacroSheets: allowMacros,
            limits: limits,
            remaining: &remaining
        )
        let parsedNames = Self.parseDefinedNames(
            from: root, tabs: tabs, sheets: &loadedSheets, workbookDefinedNames: &definedNames, workbookKeptNames: &keptNames
        )
        if !drawingIDs.isEmpty {
            let references = WorksheetReferences(sheets: loadedSheets, limits: limits, epoch1904: uses1904DateSystem)
            for index in drawingIDs.keys.sorted() {
                guard let id = drawingIDs[index] else { continue }
                try loadedSheets[index].readDrawings(
                    id: id, package: package, references: references, limits: limits, remaining: &remaining
                )
            }
        }
        self.sheets = loadedSheets
        let readPivots = try PivotXMLPackageReader.readAll(
            from: package, sheets: loadedSheets, names: allNames, limits: limits, issues: &importIssues
        )
        self.pivotTables = readPivots.pivots.map(\.model)
        for sheet in loadedSheets {
            if let sp = sheet.sourcePath { originals[sp] = sheet }
        }
        source = SpreadsheetSource(
            home: resources.home,
            workbookPath: path,
            stylePath: resources.stylePath,
            sharedStringsPath: resources.sharedStringsPath,
            metadataPath: resources.metadataPath,
            themePalette: resources.themePalette,
            originals: originals,
            originalPivots: readPivots.pivots,
            pivotCaches: readPivots.caches,
            originalNames: definedNames,
            originalProperties: properties,
            originalVariant: variant,
            chartSheetNames: parsedNames.chartSheets,
            preservedDefinedNameElements: parsedNames.preservedVisible,
            epoch1904: epoch1904,
            limits: limits,
            tabs: tabs,
            appearance: resources.appearance
        )
    }

    private static func loadWorksheetsAndDrawings(
        sheetNodes: [SwiftOfficeCore.XMLElement],
        workbookPath: String,
        package: OPCPackage,
        resources: LoadedWorkbookResources,
        epoch1904: Bool,
        allowMacroSheets: Bool,
        limits: SecurityLimits,
        remaining: inout Int
    ) throws -> (sheets: [Worksheet], originals: [String: Worksheet], drawingIDs: [Int: String], tabs: [WorkbookTab]) {
        var loadedSheets: [Worksheet] = []
        var originals: [String: Worksheet] = [:]
        var drawingIDs: [Int: String] = [:]
        var tabs: [WorkbookTab] = []
        var sheetKeys = Set<String>()

        for node in sheetNodes {
            // Legacy module tabs occupy a tab index but have no worksheet part.
            if node.attribute(localName: "id") == "", node[attribute: "name"] != nil {
                tabs.append(.preserved(node))
                continue
            }
            guard let id = node.attribute(localName: "id"), let name = node[attribute: "name"],
                  let rel = resources.relsByID[id] else {
                throw OfficeError.invalidWorkbook("Missing or unsupported worksheet relationship")
            }
            if !rel.type.hasSuffix("/worksheet") {
                guard WorkbookTab.isPreservedRelationship(rel.type) else {
                    throw OfficeError.invalidWorkbook("Missing or unsupported worksheet relationship")
                }
                if !allowMacroSheets && rel.type.lowercased().hasSuffix("macrosheet") {
                    throw OfficeError.macrosNotAllowed(
                        "Excel 4.0 macro sheet blocked (set allowMacros: true to allow)"
                    )
                }
                tabs.append(.preserved(node))
                continue
            }
            let sheetPath = try SpreadsheetXML.path(rel, from: workbookPath)
            guard sheetKeys.insert(OPCPackage.canonicalPartKey(sheetPath)).inserted else {
                throw OfficeError.invalidWorkbook("Duplicate worksheet part")
            }
            var (sheet, sheetRoot) = try Worksheet.read(
                name: name,
                sheetPath: sheetPath,
                package: package,
                styles: resources.styles,
                dateFormats: resources.dateFormats,
                dxfStyles: resources.dxfStyles,
                home: resources.home,
                strings: resources.strings,
                phonetics: resources.phonetics,
                richSIs: resources.richSIs,
                dynamicArrayCMIndices: resources.dynamicArrayCMIndices,
                richErrors: resources.richErrors,
                epoch1904: epoch1904,
                limits: limits,
                remaining: &remaining
            )
            sheet.printLayout.columnWidthUnit = resources.appearance.columnWidthUnit
            sheet.visibility = node[attribute: "state"].flatMap(WorksheetVisibility.init) ?? .visible
            sheet.sourcePath = sheetPath
            sheet.home = resources.home
            originals[sheetPath] = sheet
            if let drawID = sheetRoot.firstChild(localName: "drawing")?.attribute(localName: "id") {
                drawingIDs[loadedSheets.count] = drawID
            }
            loadedSheets.append(sheet)
            tabs.append(.worksheet(path: sheetPath))
        }
        guard !loadedSheets.isEmpty || tabs.contains(where: \.isVisibleSheet) else {
            throw OfficeError.invalidWorkbook("No worksheets")
        }
        return (loadedSheets, originals, drawingIDs, tabs)
    }

    /// Saving writes each of these parts for its purpose. With two purposes, one content would replace the other.
    private static func checkPurposes(of relationships: [OPCRelationship], workbookPath: String) throws {
        let kinds: Set<Substring> = [
            "worksheet", "styles", "sharedStrings", "sheetMetadata", "calcChain", "theme",
            "rdRichValue", "rdRichValueStructure", "rdRichValueTypes"
        ]
        var purposes: [String: Substring] = [OPCPackage.canonicalPartKey(workbookPath): "workbook"]
        for relationship in relationships {
            guard let kind = relationship.type.split(separator: "/").last, kinds.contains(kind),
                  let path = OPCPackage.resolveInternalTarget(of: relationship, relativeTo: workbookPath) else { continue }
            guard purposes.updateValue(kind, forKey: OPCPackage.canonicalPartKey(path)) ?? kind == kind else {
                throw OfficeError.invalidWorkbook("The part \(path) has two purposes")
            }
        }
    }

    private static func loadWorkbookResources(
        package: OPCPackage,
        workbookPath: String,
        limits: SecurityLimits,
        remaining: inout Int
    ) throws -> LoadedWorkbookResources {
        let relationships = package.relationships(for: workbookPath)
        try checkPurposes(of: relationships, workbookPath: workbookPath)
        func target(_ kind: String) throws -> String? {
            try relationships.first { $0.type.hasSuffix("/" + kind) }
                .map { try SpreadsheetXML.path($0, from: workbookPath) }
        }
        let themeRoot = try target("theme").flatMap { try? SpreadsheetXML.part(package, $0, limits) }
        let themePalette = SpreadsheetStyles.parseThemePalette(themeRoot)
        let stylePath = try target("styles")
        let styleRoot = try stylePath.map { try SpreadsheetXML.part(package, $0, limits).withDefaultNamespace() }
        guard styleRoot == nil || styleRoot?.localName == "styleSheet" else {
            throw OfficeError.invalidWorkbook("The styles part has other content")
        }
        let home = SpreadsheetImport(
            package: package, theme: themePalette, indexed: SpreadsheetStyles.resolvedIndexedPalette(styleRoot),
            limits: limits
        )
        let styles = SpreadsheetStyles.read(styleRoot, themePalette: themePalette, home: home)
        let dateFormats: [ParsedFormat?] = styles.map {
            guard let fmt = $0.numberFormat.map(ParsedFormat.parse), fmt.canBeCalendarDate else { return nil }
            return fmt
        }
        let dxfStyles = SpreadsheetStyles.readDXFs(styleRoot, home: home)

        let sharedStringsPath = try target("sharedStrings")
        var strings = [String]()
        var phonetics = [Int: String]()
        var richSIs = [Int: SwiftOfficeCore.XMLElement]()
        if let stringPath = sharedStringsPath {
            let found = try SpreadsheetXML.forEachSharedString(package, stringPath, limits) { si in
                let idx = strings.count
                if si.children.count == 1, case .element(let t) = si.children[0], t.name == "t" {
                    let raw: String
                    if t.children.count == 1, case .text(let s) = t.children[0] {
                        raw = s
                    } else if t.children.isEmpty {
                        raw = ""
                    } else {
                        raw = t.textContent
                    }
                    let text = SpreadsheetXML.unescape(raw)
                    try SpreadsheetXML.chargeMemory(text.utf8.count, to: &remaining)
                    strings.append(text)
                    return
                }
                let parsed = SpreadsheetXML.richStringWithPhonetic(si)
                try SpreadsheetXML.chargeMemory(parsed.text.utf8.count, to: &remaining)
                strings.append(parsed.text)
                if let ph = parsed.phonetic { phonetics[idx] = ph }
                if si.firstChild(localName: "r") != nil { richSIs[idx] = si }
            }
            guard found != nil else { throw OfficeError.missingPart(stringPath) }
        }
        let metadataPath = try target("sheetMetadata")
        let metaRoot = metadataPath.flatMap { try? SpreadsheetXML.part(package, $0, limits) }
        let dynamicArrayCMIndices = parseDynamicArrayCMIndices(metaRoot)
        func richPart(_ kind: String) throws -> SwiftOfficeCore.XMLElement? {
            guard let path = try target(kind) else { return nil }
            return try package.xmlPart(path, limits: limits)?.root
        }
        let richErrors = try RichError.read(
            metadata: metaRoot, structures: richPart("rdRichValueStructure"), values: richPart("rdRichValue")
        )
        var relsByID = [String: OPCRelationship]()
        for rel in relationships {
            guard relsByID.updateValue(rel, forKey: rel.id) == nil else {
                throw OfficeError.invalidWorkbook("Duplicate relationship \(rel.id)")
            }
        }
        return LoadedWorkbookResources(
            stylePath: stylePath,
            sharedStringsPath: sharedStringsPath,
            metadataPath: metadataPath,
            themePalette: themePalette,
            home: home,
            styles: styles,
            dateFormats: dateFormats,
            dxfStyles: dxfStyles,
            strings: strings,
            phonetics: phonetics,
            richSIs: richSIs,
            appearance: WorkbookAppearance(
                styles: styleRoot, dxfs: dxfStyles, theme: themeRoot, palette: themePalette
            ),
            dynamicArrayCMIndices: dynamicArrayCMIndices,
            richErrors: richErrors,
            relsByID: relsByID
        )
    }

    static func parseDynamicArrayCMIndices(_ metaRoot: SwiftOfficeCore.XMLElement?) -> Set<Int> {
        guard let metaRoot,
              let types = metaRoot.firstChild(localName: "metadataTypes")?.children(localName: "metadataType"),
              let xldaprIdx = types.firstIndex(where: { $0[attribute: "name"] == "XLDAPR" }) else {
            return []
        }
        let targetTypeStr = String(xldaprIdx + 1)
        let bks = metaRoot.firstChild(localName: "cellMetadata")?.children(localName: "bk") ?? []
        var indices = Set<Int>()
        for (idx, bk) in bks.enumerated()
        where bk.children(localName: "rc").contains(where: { $0[attribute: "t"] == targetTypeStr }) {
            indices.insert(idx + 1)
        }
        return indices
    }

    private static func iterationOptions(_ root: SwiftOfficeCore.XMLElement) -> IterativeCalculationOptions? {
        guard let calc = root.firstChild(localName: "calcPr"), SpreadsheetXML.flag(calc[attribute: "iterate"]) else { return nil }
        let count = calc[attribute: "iterateCount"].flatMap(Int.init) ?? 100
        let delta = calc[attribute: "iterateDelta"].flatMap(Double.init) ?? 0.001
        return IterativeCalculationOptions(maxIterations: min(32_767, count), maxChange: delta.isFinite ? delta : 0.001)
    }

    private static func parseDefinedNames(
        from root: SwiftOfficeCore.XMLElement,
        tabs: [WorkbookTab],
        sheets: inout [Worksheet],
        workbookDefinedNames: inout [String: String],
        workbookKeptNames: inout [SwiftOfficeCore.XMLElement]
    ) -> (
        chartSheets: [(sheetName: String, element: SwiftOfficeCore.XMLElement)],
        preservedVisible: [DefinedNameKey: SwiftOfficeCore.XMLElement]
    ) {
        var chartSheetNames: [(sheetName: String, element: SwiftOfficeCore.XMLElement)] = []
        var preservedVisible: [DefinedNameKey: SwiftOfficeCore.XMLElement] = [:]
        guard let namesContainer = root.firstChild(localName: "definedNames") else {
            return ([], [:])
        }
        // `localSheetId` indexes all tabs; map it to a worksheet index, or keep the name of a preserved tab.
        var worksheetIndexByTab: [Int?] = []
        var preservedNameByTab: [String?] = []
        var nextWorksheet = 0
        for tab in tabs {
            switch tab {
            case .worksheet:
                worksheetIndexByTab.append(nextWorksheet); preservedNameByTab.append(nil); nextWorksheet += 1
            case .preserved(let node):
                worksheetIndexByTab.append(nil); preservedNameByTab.append(node[attribute: "name"])
            }
        }
        for item in namesContainer.children(localName: "definedName") {
            guard let rawName = item[attribute: "name"], !rawName.isEmpty else { continue }
            let tabID = item[attribute: "localSheetId"].flatMap(Int.init)
            let validTab = tabID.flatMap { tabs.indices.contains($0) ? $0 : nil }
            if let validTab, let preservedName = preservedNameByTab[validTab] {
                chartSheetNames.append((preservedName, item))
                continue
            }
            let localID = validTab.flatMap { worksheetIndexByTab[$0] }
            if SpreadsheetXML.flag(item[attribute: "hidden"]) || rawName.hasPrefix("_xlnm.") {
                if let localID { sheets[localID].keptNames.append(item) } else { workbookKeptNames.append(item) }
                continue
            }
            var expr = item.textContent.trimmingCharacters(in: .whitespacesAndNewlines)
            if expr.hasPrefix("=") { expr.removeFirst() }
            guard !expr.isEmpty else { continue }
            if let localID {
                sheets[localID].definedNames[rawName] = expr
                let key = DefinedNameKey(sheetNameLower: sheets[localID].name.lowercased(), nameLower: rawName.lowercased())
                preservedVisible[key] = item
            } else {
                workbookDefinedNames[rawName] = expr
                let key = DefinedNameKey(sheetNameLower: nil, nameLower: rawName.lowercased())
                preservedVisible[key] = item
            }
        }
        return (chartSheetNames, preservedVisible)
    }
}
