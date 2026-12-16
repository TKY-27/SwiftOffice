import Foundation
import SwiftOfficeCore

struct DefinedNameKey: Hashable, Sendable {
    let sheetNameLower: String?
    let nameLower: String
}

struct SpreadsheetSource: Sendable {
    let package: OPCPackage
    let workbookPath: String
    let stylePath: String?
    let sharedStringsPath: String?
    let themePalette: [String]
    let originals: [String: Worksheet]
    let originalPivotTables: [PivotTable]
    let hiddenDefinedNames: [(sheetName: String?, element: SwiftOfficeCore.XMLElement)]
    let preservedDefinedNameElements: [DefinedNameKey: SwiftOfficeCore.XMLElement]
    let epoch1904: Bool
    let limits: SecurityLimits
}

enum SpreadsheetXML {
    static let namespace = "http://schemas.openxmlformats.org/spreadsheetml/2006/main"
    static let drawingNamespace = "http://schemas.openxmlformats.org/drawingml/2006/spreadsheetDrawing"
    static let dynamicArrayNamespace = "http://schemas.microsoft.com/office/spreadsheetml/2017/dynamicarray"
    static let content = "application/vnd.openxmlformats-officedocument.spreadsheetml."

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
        guard let doc = try package.xmlPart(path, limits: limits) else { throw OfficeError.missingRequiredPart(path) }
        return doc.root
    }

    static func path(_ relationship: OPCRelationship, from source: String) throws -> String {
        guard !relationship.isExternal, !relationship.target.contains("://") else {
            throw SpreadsheetError.invalidWorkbook("Expected an internal part for \(relationship.id)")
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
        guard text.contains("_x") else { return text }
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
        let chars = Array(formula)
        let n = chars.count
        var out = ""
        out.reserveCapacity(n + 8)
        var i = 0

        while i < n {
            if let nextIdx = consumeProtectedToken(chars, from: i, into: &out) {
                i = nextIdx
                continue
            }
            let ch = chars[i]
            if !isIdentifierPreceding(chars, before: i),
               let (shifted, nextIdx) = tryShiftReference(chars, from: i, dRow: dRow, dCol: dCol) {
                out += shifted
                i = nextIdx
                continue
            }
            out.append(ch)
            i += 1
        }
        return out
    }

    private static func isIdentifierPreceding(_ chars: [Character], before index: Int) -> Bool {
        guard index > 0 else { return false }
        let p = chars[index - 1]
        return p.isLetter || p.isNumber || p == "_" || p == "." || p == "\\" || p == "?"
    }

    private static func consumeProtectedToken(
        _ chars: [Character],
        from start: Int,
        into out: inout String
    ) -> Int? {
        let n = chars.count
        let ch = chars[start]
        if ch == "\"" || ch == "'" {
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
        if ch == "[" {
            var i = start
            var depth = 0
            while i < n {
                let c = chars[i]
                if c == "'" && i + 1 < n {
                    out.append(c)
                    out.append(chars[i + 1])
                    i += 2
                    continue
                }
                out.append(c)
                if c == "[" {
                    depth += 1
                } else if c == "]" {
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
        _ chars: [Character],
        from start: Int,
        dRow: Int,
        dCol: Int
    ) -> (String, Int)? {
        let ch = chars[start]
        if ch == "$" || (ch.isASCII && ch.isNumber) {
            if let hit = tryShiftRowRange(chars, from: start, dRow: dRow) {
                return hit
            }
        }
        if ch == "$" || (ch.isASCII && ch.isLetter) {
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
        _ chars: [Character],
        from start: Int,
        dRow: Int,
        dCol: Int
    ) -> (String, Int)? {
        let n = chars.count
        var j = start
        var colAbs = false
        if chars[j] == "$" { colAbs = true; j += 1 }
        let colStart = j
        while j < n && chars[j].isASCII && chars[j].isLetter { j += 1 }
        guard (1...3).contains(j - colStart), j < n else { return nil }

        var rowAbs = false
        let beforeRowDollar = j
        if chars[j] == "$" { rowAbs = true; j += 1 }
        let rowStart = j
        while j < n && chars[j].isASCII && chars[j].isNumber { j += 1 }
        guard j > rowStart, chars[rowStart] != "0" else { return nil }
        if j < n {
            let nc = chars[j]
            if nc.isLetter || nc.isNumber || nc == "_" || nc == "." || nc == "(" || nc == "!" || nc == "[" {
                return nil
            }
        }
        let colSub = Substring(String(chars[colStart..<beforeRowDollar]))
        guard let colIdx = CellAddress.columnIndex(from: colSub),
              let rowIdx = Int(String(chars[rowStart..<j])),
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
        return (shifted.formattedA1(columnAbsolute: colAbs, rowAbsolute: rowAbs), j)
    }

    private static func tryShiftColumnRange(_ chars: [Character], from start: Int, dCol: Int) -> (String, Int)? {
        let n = chars.count
        var j = start
        var abs1 = false
        if j < n && chars[j] == "$" { abs1 = true; j += 1 }
        let c1Start = j
        while j < n && chars[j].isASCII && chars[j].isLetter { j += 1 }
        guard (1...3).contains(j - c1Start), j < n, chars[j] == ":" else { return nil }
        let c1End = j
        j += 1
        var abs2 = false
        if j < n && chars[j] == "$" { abs2 = true; j += 1 }
        let c2Start = j
        while j < n && chars[j].isASCII && chars[j].isLetter { j += 1 }
        guard (1...3).contains(j - c2Start) else { return nil }
        if j < n {
            let nc = chars[j]
            if nc.isLetter || nc.isNumber || nc == "_" || nc == "$" || nc == "!" || nc == "(" || nc == "[" {
                return nil
            }
        }
        guard let col1 = CellAddress.columnIndex(from: Substring(String(chars[c1Start..<c1End]))),
              let col2 = CellAddress.columnIndex(from: Substring(String(chars[c2Start..<j]))) else {
            return nil
        }
        let nc1 = abs1 ? col1 : col1 + dCol
        let nc2 = abs2 ? col2 : col2 + dCol
        guard (1...CellAddress.maxColumn).contains(nc1), (1...CellAddress.maxColumn).contains(nc2) else {
            return ("#REF!", j)
        }
        let s1 = (abs1 ? "$" : "") + CellAddress.columnName(for: nc1)
        let s2 = (abs2 ? "$" : "") + CellAddress.columnName(for: nc2)
        return ("\(s1):\(s2)", j)
    }

    private static func tryShiftRowRange(_ chars: [Character], from start: Int, dRow: Int) -> (String, Int)? {
        let n = chars.count
        var j = start
        var abs1 = false
        if j < n && chars[j] == "$" { abs1 = true; j += 1 }
        let r1Start = j
        while j < n && chars[j].isASCII && chars[j].isNumber { j += 1 }
        guard j > r1Start, chars[r1Start] != "0", j < n, chars[j] == ":" else { return nil }
        let r1End = j
        j += 1
        var abs2 = false
        if j < n && chars[j] == "$" { abs2 = true; j += 1 }
        let r2Start = j
        while j < n && chars[j].isASCII && chars[j].isNumber { j += 1 }
        guard j > r2Start, chars[r2Start] != "0" else { return nil }
        if j < n {
            let nc = chars[j]
            if nc.isLetter || nc.isNumber || nc == "_" || nc == "." || nc == "!" {
                return nil
            }
        }
        guard let row1 = Int(String(chars[r1Start..<r1End])),
              let row2 = Int(String(chars[r2Start..<j])),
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
        return ("\(s1):\(s2)", j)
    }
}

extension Workbook {
    private struct LoadedWorkbookResources {
        let stylePath: String?
        let sharedStringsPath: String?
        let themePalette: [String]
        let styles: [CellStyle]
        let isDateStyles: [Bool]
        let dxfStyles: [CellStyle]
        let strings: [String]
        let phonetics: [String?]
        let richSIs: [SwiftOfficeCore.XMLElement?]
        let dynamicArrayCMIndices: Set<Int>
        let relsByID: [String: OPCRelationship]
    }

    public init(
        data: Data,
        limits: SecurityLimits = .standard,
        allowMacroAndTemplateVariants: Bool = false
    ) throws {
        try self.init(
            package: OPCPackage(data: data, limits: limits),
            limits: limits,
            allowMacroAndTemplateVariants: allowMacroAndTemplateVariants
        )
    }

    package init(
        package: OPCPackage,
        limits: SecurityLimits,
        allowMacroAndTemplateVariants: Bool = true
    ) throws {
        let format = try package.officeFormat(allowMacroAndTemplateVariants: allowMacroAndTemplateVariants)
        guard format == .xlsx else { throw SpreadsheetError.invalidWorkbook("Expected XLSX") }
        self.variant = (try? package.officeVariant()) ?? .xlsx
        guard let main = package.relationships(for: "/").first(where: { $0.type.hasSuffix("/officeDocument") })
        else { throw OfficeError.missingRequiredPart("officeDocument") }
        let path = try SpreadsheetXML.path(main, from: "/")
        let root = try SpreadsheetXML.part(package, path, limits)
        guard root.localName == "workbook", let list = root.firstChild(localName: "sheets") else {
            throw SpreadsheetError.invalidWorkbook("Expected SpreadsheetML workbook and sheets")
        }
        let epoch1904 = SpreadsheetXML.flag(root.firstChild(localName: "workbookPr")?[attribute: "date1904"])
        uses1904DateSystem = epoch1904
        properties = (try? package.readDocumentProperties(limits: limits)) ?? .init()
        definedNames = [:]
        pivotTables = []

        let resources = try Self.loadWorkbookResources(package: package, workbookPath: path, limits: limits)
        var remaining = limits.maxTotalUncompressedSize
        var (loadedSheets, originals, drawingIDs) = try Self.loadWorksheetsAndDrawings(
            sheetNodes: list.children(localName: "sheet"),
            workbookPath: path,
            package: package,
            resources: resources,
            epoch1904: epoch1904,
            limits: limits,
            remaining: &remaining
        )
        let parsedNames = Self.parseDefinedNames(
            from: root, sheets: &loadedSheets, workbookDefinedNames: &definedNames
        )
        if !drawingIDs.isEmpty {
            let references = WorksheetReferences(sheets: loadedSheets, limits: limits)
            for index in drawingIDs.keys.sorted() {
                guard let id = drawingIDs[index] else { continue }
                try loadedSheets[index].readDrawings(
                    id: id, package: package, references: references, limits: limits, remaining: &remaining
                )
            }
        }
        self.sheets = loadedSheets
        let readPivots = (try? PivotTableEngine.readPivots(from: package, sheets: loadedSheets, limits: limits)) ?? []
        self.pivotTables = readPivots
        for sheet in loadedSheets {
            if let sp = sheet.sourcePath { originals[sp] = sheet }
        }
        source = SpreadsheetSource(
            package: package,
            workbookPath: path,
            stylePath: resources.stylePath,
            sharedStringsPath: resources.sharedStringsPath,
            themePalette: resources.themePalette,
            originals: originals,
            originalPivotTables: readPivots,
            hiddenDefinedNames: parsedNames.hidden,
            preservedDefinedNameElements: parsedNames.preservedVisible,
            epoch1904: epoch1904,
            limits: limits
        )
    }

    private static func loadWorksheetsAndDrawings(
        sheetNodes: [SwiftOfficeCore.XMLElement],
        workbookPath: String,
        package: OPCPackage,
        resources: LoadedWorkbookResources,
        epoch1904: Bool,
        limits: SecurityLimits,
        remaining: inout Int
    ) throws -> (sheets: [Worksheet], originals: [String: Worksheet], drawingIDs: [Int: String]) {
        var loadedSheets: [Worksheet] = []
        var originals: [String: Worksheet] = [:]
        var drawingIDs: [Int: String] = [:]

        for node in sheetNodes {
            guard let id = node.attribute(localName: "id"), let name = node[attribute: "name"],
                  let rel = resources.relsByID[id], rel.type.hasSuffix("/worksheet") else {
                throw SpreadsheetError.invalidWorkbook("Missing or unsupported worksheet relationship")
            }
            let sheetPath = try SpreadsheetXML.path(rel, from: workbookPath)
            guard originals[sheetPath] == nil else {
                throw SpreadsheetError.invalidWorkbook("Duplicate worksheet part")
            }
            let sheetRoot = try SpreadsheetXML.part(package, sheetPath, limits)
            var sheet = try Worksheet.read(
                sheetRoot,
                name: name,
                sheetPath: sheetPath,
                package: package,
                styles: resources.styles,
                isDateStyles: resources.isDateStyles,
                dxfStyles: resources.dxfStyles,
                themePalette: resources.themePalette,
                strings: resources.strings,
                phonetics: resources.phonetics,
                richSIs: resources.richSIs,
                dynamicArrayCMIndices: resources.dynamicArrayCMIndices,
                epoch1904: epoch1904,
                limits: limits,
                remaining: &remaining
            )
            let rawState = node[attribute: "state"]
            if rawState == "hidden" || rawState == "veryHidden" {
                sheet.rawVisibilityState = rawState
                sheet.isHidden = true
            } else {
                sheet.rawVisibilityState = nil
                sheet.isHidden = false
            }
            sheet.sourcePath = sheetPath
            originals[sheetPath] = sheet
            if let drawID = sheetRoot.firstChild(localName: "drawing")?.attribute(localName: "id") {
                drawingIDs[loadedSheets.count] = drawID
            }
            loadedSheets.append(sheet)
        }
        guard !loadedSheets.isEmpty else { throw SpreadsheetError.invalidWorkbook("No worksheets") }
        return (loadedSheets, originals, drawingIDs)
    }

    private static func loadWorkbookResources(
        package: OPCPackage,
        workbookPath: String,
        limits: SecurityLimits
    ) throws -> LoadedWorkbookResources {
        let relationships = package.relationships(for: workbookPath)
        func target(_ kind: String) throws -> String? {
            try relationships.first { $0.type.hasSuffix("/" + kind) }
                .map { try SpreadsheetXML.path($0, from: workbookPath) }
        }
        let themeRoot = try target("theme").flatMap { try? SpreadsheetXML.part(package, $0, limits) }
        let themePalette = SpreadsheetStyles.parseThemePalette(themeRoot)
        let stylePath = try target("styles")
        let styleRoot = try stylePath.map { try SpreadsheetXML.part(package, $0, limits) }
        let styles = SpreadsheetStyles.read(styleRoot, themePalette: themePalette)
        let isDateStyles = styles.map { SpreadsheetFormat.isDate($0.numberFormat) }
        let dxfStyles = SpreadsheetStyles.readDXFs(styleRoot, themePalette: themePalette)

        let sharedStringsPath = try target("sharedStrings")
        var strings = [String]()
        var phonetics = [String?]()
        var richSIs = [SwiftOfficeCore.XMLElement?]()
        if let stringPath = sharedStringsPath {
            let sst = try SpreadsheetXML.part(package, stringPath, limits)
            let siNodes = sst.children(localName: "si")
            strings.reserveCapacity(siNodes.count)
            phonetics.reserveCapacity(siNodes.count)
            richSIs.reserveCapacity(siNodes.count)
            for si in siNodes {
                let parsed = SpreadsheetXML.richStringWithPhonetic(si)
                strings.append(parsed.text)
                phonetics.append(parsed.phonetic)
                richSIs.append(si.firstChild(localName: "r") != nil ? si : nil)
            }
        }
        let metaRoot = try target("sheetMetadata").flatMap { try? SpreadsheetXML.part(package, $0, limits) }
        let dynamicArrayCMIndices = parseDynamicArrayCMIndices(metaRoot)
        var relsByID = [String: OPCRelationship]()
        for rel in relationships {
            guard relsByID.updateValue(rel, forKey: rel.id) == nil else {
                throw SpreadsheetError.invalidWorkbook("Duplicate relationship \(rel.id)")
            }
        }
        return LoadedWorkbookResources(
            stylePath: stylePath,
            sharedStringsPath: sharedStringsPath,
            themePalette: themePalette,
            styles: styles,
            isDateStyles: isDateStyles,
            dxfStyles: dxfStyles,
            strings: strings,
            phonetics: phonetics,
            richSIs: richSIs,
            dynamicArrayCMIndices: dynamicArrayCMIndices,
            relsByID: relsByID
        )
    }

    private static func parseDynamicArrayCMIndices(_ metaRoot: SwiftOfficeCore.XMLElement?) -> Set<Int> {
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

    private static func parseDefinedNames(
        from root: SwiftOfficeCore.XMLElement,
        sheets: inout [Worksheet],
        workbookDefinedNames: inout [String: String]
    ) -> (
        hidden: [(sheetName: String?, element: SwiftOfficeCore.XMLElement)],
        preservedVisible: [DefinedNameKey: SwiftOfficeCore.XMLElement]
    ) {
        var hiddenDefinedNames: [(sheetName: String?, element: SwiftOfficeCore.XMLElement)] = []
        var preservedVisible: [DefinedNameKey: SwiftOfficeCore.XMLElement] = [:]
        guard let namesContainer = root.firstChild(localName: "definedNames") else {
            return ([], [:])
        }
        for item in namesContainer.children(localName: "definedName") {
            guard let rawName = item[attribute: "name"], !rawName.isEmpty else { continue }
            let localID = item[attribute: "localSheetId"].flatMap(Int.init)
            let sheetName = localID.flatMap { sheets.indices.contains($0) ? sheets[$0].name : nil }
            if SpreadsheetXML.flag(item[attribute: "hidden"]) || rawName.hasPrefix("_xlnm.") {
                hiddenDefinedNames.append((sheetName, item))
                continue
            }
            var expr = item.textContent.trimmingCharacters(in: .whitespacesAndNewlines)
            if expr.hasPrefix("=") { expr.removeFirst() }
            guard !expr.isEmpty else { continue }
            if let localID, sheets.indices.contains(localID) {
                sheets[localID].definedNames[rawName] = expr
                let key = DefinedNameKey(sheetNameLower: sheets[localID].name.lowercased(), nameLower: rawName.lowercased())
                preservedVisible[key] = item
            } else {
                workbookDefinedNames[rawName] = expr
                let key = DefinedNameKey(sheetNameLower: nil, nameLower: rawName.lowercased())
                preservedVisible[key] = item
            }
        }
        return (hiddenDefinedNames, preservedVisible)
    }
}
