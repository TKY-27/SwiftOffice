import Foundation
import SwiftOfficeCore

struct SpreadsheetSource: Sendable {
    let package: OPCPackage
    let workbookPath: String
    let stylePath: String?
    let sharedStringsPath: String?
    let themePalette: [String]
    let originals: [String: Worksheet]
    let originalPivotTables: [PivotTable]
    let hiddenDefinedNames: [(sheetName: String?, element: SwiftOfficeCore.XMLElement)]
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

    static func part(_ package: OPCPackage, _ path: String, _ limits: SecurityLimits) throws -> SwiftOfficeCore.XMLElement {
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
        var text = ""
        for node in element.elementChildren {
            if node.localName == "t" { text += node.textContent }
            if node.localName == "r" { text += node.firstChild(localName: "t")?.textContent ?? "" }
        }
        return unescape(text)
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
            // Literal `_xHHHH_` sequence in user text must be escaped as `_x005F_xHHHH_`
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
            let ch = chars[i]
            if ch == "\"" {
                out.append(ch); i += 1
                while i < n {
                    out.append(chars[i])
                    if chars[i] == "\"" {
                        if i + 1 < n && chars[i + 1] == "\"" {
                            out.append(chars[i + 1]); i += 2; continue
                        }
                        i += 1; break
                    }
                    i += 1
                }
                continue
            }
            if ch == "'" {
                out.append(ch); i += 1
                while i < n {
                    out.append(chars[i])
                    if chars[i] == "'" {
                        if i + 1 < n && chars[i + 1] == "'" {
                            out.append(chars[i + 1]); i += 2; continue
                        }
                        i += 1; break
                    }
                    i += 1
                }
                continue
            }
            // Structured table reference `[Amount]` or `[[#This Row],[Q1]]`: never shift column names inside `[...]`!
            if ch == "[" {
                var depth = 0
                while i < n {
                    let c = chars[i]
                    if c == "'" && i + 1 < n {
                        out.append(c); out.append(chars[i + 1]); i += 2; continue
                    }
                    out.append(c)
                    if c == "[" { depth += 1 } else if c == "]" {
                        depth -= 1
                        if depth <= 0 { i += 1; break }
                    }
                    i += 1
                }
                continue
            }

            let prevIsIdent: Bool = {
                guard i > 0 else { return false }
                let p = chars[i - 1]
                return p.isLetter || p.isNumber || p == "_" || p == "." || p == "\\" || p == "?"
            }()

            if !prevIsIdent {
                // 1. Check row range `1:5` or `$1:$5`
                if ch == "$" || (ch.isASCII && ch.isNumber) {
                    if let (shiftedRowRange, nextIdx) = tryShiftRowRange(chars, from: i, dRow: dRow) {
                        out += shiftedRowRange
                        i = nextIdx
                        continue
                    }
                }
                // 2. Check column range `A:C` or `$A:$C`
                if ch == "$" || (ch.isASCII && ch.isLetter) {
                    if let (shiftedColRange, nextIdx) = tryShiftColumnRange(chars, from: i, dCol: dCol) {
                        out += shiftedColRange
                        i = nextIdx
                        continue
                    }
                }
                // 3. Check A1 cell reference `A1`, `$A1`, `A$1`, `$A$1`
                if ch == "$" || (ch.isASCII && ch.isLetter) {
                    var j = i
                    var colAbs = false
                    if chars[j] == "$" { colAbs = true; j += 1 }
                    let colStart = j
                    while j < n && chars[j].isASCII && chars[j].isLetter { j += 1 }
                    let colLen = j - colStart
                    if (1...3).contains(colLen), j < n {
                        var rowAbs = false
                        let beforeRowDollar = j
                        if chars[j] == "$" { rowAbs = true; j += 1 }
                        let rowStart = j
                        while j < n && chars[j].isASCII && chars[j].isNumber { j += 1 }
                        let rowLen = j - rowStart
                        let validEnd: Bool
                        if j < n {
                            let nc = chars[j]
                            validEnd = !(
                                nc.isLetter || nc.isNumber || nc == "_" ||
                                nc == "." || nc == "(" || nc == "!" || nc == "["
                            )
                        } else {
                            validEnd = true
                        }
                        if rowLen > 0, chars[rowStart] != "0", validEnd,
                           let colIdx = CellAddress.columnIndex(from: Substring(String(chars[colStart..<beforeRowDollar]))),
                           let rowIdx = Int(String(chars[rowStart..<j])), (1...CellAddress.maxRow).contains(rowIdx) {
                            let newCol = colAbs ? colIdx : colIdx + dCol
                            let newRow = rowAbs ? rowIdx : rowIdx + dRow
                            if (1...CellAddress.maxColumn).contains(newCol), (1...CellAddress.maxRow).contains(newRow) {
                                let shifted = CellAddress(uncheckedRow: newRow, column: newCol)
                                out += shifted.formattedA1(columnAbsolute: colAbs, rowAbsolute: rowAbs)
                            } else {
                                out += "#REF!"
                            }
                            i = j
                            continue
                        }
                    }
                }
            }
            out.append(ch)
            i += 1
        }
        return out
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
        uses1904DateSystem = SpreadsheetXML.flag(root.firstChild(localName: "workbookPr")?[attribute: "date1904"])
        properties = (try? package.readDocumentProperties(limits: limits)) ?? .init()
        definedNames = [:]
        pivotTables = []

        let relationships = package.relationships(for: path)
        func target(_ kind: String) throws -> String? {
            try relationships.first { $0.type.hasSuffix("/" + kind) }.map { try SpreadsheetXML.path($0, from: path) }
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
        if let stringPath = sharedStringsPath {
            let sst = try SpreadsheetXML.part(package, stringPath, limits)
            strings = sst.children(localName: "si").map(SpreadsheetXML.richString)
        }
        var byID = [String: OPCRelationship]()
        for rel in relationships {
            guard byID.updateValue(rel, forKey: rel.id) == nil else {
                throw SpreadsheetError.invalidWorkbook("Duplicate relationship \(rel.id)")
            }
        }
        sheets = []
        var originals = [String: Worksheet]()
        var remaining = limits.maxTotalUncompressedSize
        var drawingIDs = [Int: String]()
        for node in list.children(localName: "sheet") {
            guard let id = node.attribute(localName: "id"), let name = node[attribute: "name"],
                  let rel = byID[id], rel.type.hasSuffix("/worksheet") else {
                throw SpreadsheetError.invalidWorkbook("Missing or unsupported worksheet relationship")
            }
            let sheetPath = try SpreadsheetXML.path(rel, from: path)
            guard originals[sheetPath] == nil else { throw SpreadsheetError.invalidWorkbook("Duplicate worksheet part") }
            let sheetRoot = try SpreadsheetXML.part(package, sheetPath, limits)
            var sheet = try Worksheet.read(
                sheetRoot,
                name: name,
                sheetPath: sheetPath,
                package: package,
                styles: styles,
                isDateStyles: isDateStyles,
                dxfStyles: dxfStyles,
                themePalette: themePalette,
                strings: strings,
                epoch1904: uses1904DateSystem,
                limits: limits,
                remaining: &remaining
            )
            sheet.isHidden = ["hidden", "veryHidden"].contains(node[attribute: "state"] ?? "")
            sheet.sourcePath = sheetPath
            if let id = sheetRoot.firstChild(localName: "drawing")?.attribute(localName: "id") {
                drawingIDs[sheets.count] = id
            }
            sheets.append(sheet)
        }
        guard !sheets.isEmpty else { throw SpreadsheetError.invalidWorkbook("No worksheets") }

        var hiddenDefinedNames: [(sheetName: String?, element: SwiftOfficeCore.XMLElement)] = []
        if let namesContainer = root.firstChild(localName: "definedNames") {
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
                } else {
                    definedNames[rawName] = expr
                }
            }
        }

        if !drawingIDs.isEmpty {
            let references = WorksheetReferences(sheets: sheets, limits: limits)
            for index in drawingIDs.keys.sorted() {
                guard let id = drawingIDs[index] else { continue }
                try sheets[index].readDrawings(
                    id: id, package: package, references: references, limits: limits, remaining: &remaining
                )
            }
        }
        let readPivots = (try? PivotTableEngine.readPivots(from: package, sheets: sheets, limits: limits)) ?? []
        self.pivotTables = readPivots
        for sheet in sheets {
            if let sp = sheet.sourcePath { originals[sp] = sheet }
        }
        source = SpreadsheetSource(
            package: package,
            workbookPath: path,
            stylePath: stylePath,
            sharedStringsPath: sharedStringsPath,
            themePalette: themePalette,
            originals: originals,
            originalPivotTables: readPivots,
            hiddenDefinedNames: hiddenDefinedNames,
            epoch1904: uses1904DateSystem,
            limits: limits
        )
    }
}

extension Worksheet {
    static func read(
        _ root: SwiftOfficeCore.XMLElement,
        name: String,
        sheetPath: String,
        package: OPCPackage,
        styles: [CellStyle],
        isDateStyles: [Bool],
        dxfStyles: [CellStyle],
        themePalette: [String],
        strings: [String],
        epoch1904: Bool,
        limits: SecurityLimits,
        remaining: inout Int
    ) throws -> Worksheet {
        guard root.localName == "worksheet", let data = root.firstChild(localName: "sheetData") else {
            throw SpreadsheetError.invalidWorkbook("Expected worksheet and sheetData")
        }
        var result = Worksheet(name: name)
        if let tabNode = root.firstChild(localName: "sheetPr")?.firstChild(localName: "tabColor") {
            result.tabColor = SpreadsheetStyles.resolveColor(tabNode, theme: themePalette)
        }
        if let pane = root.firstChild(localName: "sheetViews")?
            .firstChild(localName: "sheetView")?
            .firstChild(localName: "pane"),
           let state = pane[attribute: "state"], state.hasPrefix("frozen") {
            let cols = pane[attribute: "xSplit"].flatMap(Double.init).map { max(0, Int($0.rounded())) } ?? 0
            let rows = pane[attribute: "ySplit"].flatMap(Double.init).map { max(0, Int($0.rounded())) } ?? 0
            if rows > 0 || cols > 0 {
                result.freezePane = WorksheetFreezePane(frozenRows: rows, frozenColumns: cols)
            }
        }
        if let afRef = root.firstChild(localName: "autoFilter")?[attribute: "ref"],
           let afRange = try? CellRange(afRef) {
            result.autoFilterRange = afRange
        }

        var columnBudget = CellAddress.maxColumn * 4
        for node in root.firstChild(localName: "cols")?.children(localName: "col") ?? [] {
            guard let first = node[attribute: "min"].flatMap(Int.init),
                  let last = node[attribute: "max"].flatMap(Int.init),
                  first > 0, first <= last, last <= CellAddress.maxColumn else {
                throw SpreadsheetError.invalidWorkbook("Invalid column bounds")
            }
            columnBudget -= last - first + 1
            guard columnBudget >= 0 else { throw OfficeError.securityLimitExceeded("Repeated column ranges") }
            let width = node[attribute: "width"].flatMap(Double.init)
            for index in first...last {
                if let width, width.isFinite, width >= 0 { result.columnWidths[index] = width }
                if SpreadsheetXML.flag(node[attribute: "hidden"]) { result.hiddenColumns.insert(index) }
            }
        }

        var sharedFormulas: [Int: (anchor: CellAddress, expression: String)] = [:]
        var activeSpillRanges: [CellRange] = []
        var previous = 0
        for row in data.children(localName: "row") {
            let index = row[attribute: "r"].flatMap(Int.init) ?? previous + 1
            guard (1...CellAddress.maxRow).contains(index) else { throw SpreadsheetError.invalidAddress(String(index)) }
            previous = index
            if let height = row[attribute: "ht"].flatMap(Double.init), height.isFinite, height >= 0 {
                result.rowHeights[index] = height
            }
            if SpreadsheetXML.flag(row[attribute: "hidden"]) { result.hiddenRows.insert(index) }
            var column = 0
            for cell in row.children(localName: "c") {
                let address = try cell[attribute: "r"].map { try CellAddress($0) }
                    ?? CellAddress(row: index, column: column + 1)
                guard address.row == index, result.cells[address] == nil else {
                    throw SpreadsheetError.invalidCell(address.description)
                }
                column = address.column
                let styleIndex = cell[attribute: "s"] ?? row[attribute: "s"] ?? "0"
                guard let id = Int(styleIndex), styles.indices.contains(id) else {
                    throw SpreadsheetError.invalidCell("Invalid style for \(address)")
                }
                let style = styles[id]
                var formula: String?
                var spillRange: CellRange?
                if let fNode = cell.firstChild(localName: "f") {
                    let rawFormula = ExcelNameNormalizer.stripXMLQualification(fNode.textContent)
                    if fNode[attribute: "t"] == "shared", let si = fNode[attribute: "si"].flatMap(Int.init) {
                        if !rawFormula.isEmpty {
                            sharedFormulas[si] = (address, rawFormula)
                            formula = rawFormula
                        } else if let master = sharedFormulas[si] {
                            formula = SpreadsheetXML.shiftSharedFormula(
                                master.expression, from: master.anchor, to: address
                            )
                        }
                    } else if fNode[attribute: "t"] == "array" {
                        if !rawFormula.isEmpty {
                            formula = rawFormula
                            if let refAttr = fNode[attribute: "ref"],
                               let parsedRange = try? CellRange(refAttr),
                               parsedRange.start == address,
                               parsedRange.rowCount > 1 || parsedRange.columnCount > 1 {
                                spillRange = parsedRange
                                activeSpillRanges.append(parsedRange)
                            }
                        }
                    } else if !rawFormula.isEmpty {
                        formula = rawFormula
                    }
                }
                let value = try cellValue(
                    cell, strings: strings, isDateStyle: isDateStyles[id], epoch1904: epoch1904
                )
                if case .text(let string) = value { remaining -= string.utf8.count }
                guard remaining >= 0 else { throw OfficeError.securityLimitExceeded("Expanded spreadsheet strings") }
                var builtCell = Cell(value, style: style, formula: formula)
                builtCell.spillTargetRange = spillRange
                if formula == nil && !activeSpillRanges.isEmpty && activeSpillRanges.contains(where: { $0.contains(address) }) {
                    builtCell.isSpilledValue = true
                }
                result.cells[address] = builtCell
            }
        }

        if let merges = root.firstChild(localName: "mergeCells") {
            result.mergedRanges = try merges.children(localName: "mergeCell").map {
                try CellRange($0[attribute: "ref"] ?? "")
            }
        }

        result.conditionalFormats = readConditionalFormats(root, dxfStyles: dxfStyles, theme: themePalette)
        result.dataValidations = readDataValidations(root)
        result.pageSetup = readPageSetup(root)
        result.sparklineGroups = SparklineXMLCodec.parse(from: root)

        let sheetRels = Dictionary(
            package.relationships(for: sheetPath).map { ($0.id, $0) },
            uniquingKeysWith: { a, _ in a }
        )

        if let hyperlinksNode = root.firstChild(localName: "hyperlinks") {
            for linkNode in hyperlinksNode.children(localName: "hyperlink") {
                guard let ref = linkNode[attribute: "ref"] else { continue }
                let targetAddrs: [CellAddress]
                if let single = try? CellAddress(ref) {
                    targetAddrs = [single]
                } else if let range = try? CellRange(ref),
                          range.rowCount * range.columnCount <= 4096 {
                    var addrs: [CellAddress] = []
                    for r in range.start.row...range.end.row {
                        for c in range.start.column...range.end.column {
                            addrs.append(CellAddress(uncheckedRow: r, column: c))
                        }
                    }
                    targetAddrs = addrs
                } else {
                    continue
                }
                var target: String?
                if let rid = linkNode.attribute(localName: "id"), let rel = sheetRels[rid] {
                    target = rel.target
                    if let loc = linkNode[attribute: "location"], !loc.isEmpty {
                        target = (target ?? "") + "#" + loc
                    }
                } else if let loc = linkNode[attribute: "location"], !loc.isEmpty {
                    target = loc
                }
                if let target, !target.isEmpty {
                    for addr in targetAddrs {
                        var existing = result.cells[addr] ?? Cell()
                        existing.hyperlink = target
                        result.cells[addr] = existing
                    }
                }
            }
        }

        if let tableParts = root.firstChild(localName: "tableParts") {
            for tp in tableParts.children(localName: "tablePart") {
                guard let rid = tp.attribute(localName: "id"),
                      let rel = sheetRels[rid], rel.type.hasSuffix("/table"),
                      let tPath = try? SpreadsheetXML.path(rel, from: sheetPath),
                      let tRoot = try? SpreadsheetXML.part(package, tPath, limits),
                      tRoot.localName == "table",
                      let tRef = tRoot[attribute: "ref"],
                      let tRange = try? CellRange(tRef) else { continue }
                let tName = tRoot[attribute: "displayName"] ?? tRoot[attribute: "name"] ?? "Table\(result.tables.count + 1)"
                let hasHeader = (tRoot[attribute: "headerRowCount"].flatMap(Int.init) ?? 1) > 0
                let hasTotals = (tRoot[attribute: "totalsRowCount"].flatMap(Int.init) ?? 0) > 0
                let cols = tRoot.firstChild(localName: "tableColumns")?
                    .children(localName: "tableColumn")
                    .compactMap { $0[attribute: "name"] } ?? []
                result.tables.append(SpreadsheetTable(
                    name: tName,
                    sheetName: name,
                    range: tRange,
                    columnNames: cols,
                    hasHeaderRow: hasHeader,
                    hasTotalsRow: hasTotals
                ))
            }
        }

        for rel in package.relationships(for: sheetPath) where rel.type.hasSuffix("/comments") && !rel.isExternal {
            if let cPath = try? SpreadsheetXML.path(rel, from: sheetPath),
               let cRoot = try? SpreadsheetXML.part(package, cPath, limits),
               cRoot.localName == "comments" {
                let authors = cRoot.firstChild(localName: "authors")?
                    .children(localName: "author")
                    .map(\.textContent) ?? []
                for cNode in cRoot.firstChild(localName: "commentList")?.children(localName: "comment") ?? [] {
                    guard let ref = cNode[attribute: "ref"], let addr = try? CellAddress(ref) else { continue }
                    let authorID = cNode[attribute: "authorId"].flatMap(Int.init) ?? -1
                    let author = authors.indices.contains(authorID) ? authors[authorID] : ""
                    let text = cNode.firstChild(localName: "text").map(SpreadsheetXML.richString) ?? ""
                    result.comments[addr] = CellComment(author: author, text: text)
                }
            }
        }

        return result
    }

    private static func readPageSetup(_ root: SwiftOfficeCore.XMLElement) -> WorksheetPageSetup? {
        let marginsNode = root.firstChild(localName: "pageMargins")
        let setupNode = root.firstChild(localName: "pageSetup")
        guard marginsNode != nil || setupNode != nil else { return nil }

        var margins: WorksheetPageMargins?
        if let m = marginsNode {
            func dbl(_ key: String, fallback: Double) -> Double {
                m[attribute: key].flatMap(Double.init) ?? fallback
            }
            margins = WorksheetPageMargins(
                left: dbl("left", fallback: 0.7),
                right: dbl("right", fallback: 0.7),
                top: dbl("top", fallback: 0.75),
                bottom: dbl("bottom", fallback: 0.75),
                header: dbl("header", fallback: 0.3),
                footer: dbl("footer", fallback: 0.3)
            )
        }

        let orient = setupNode?[attribute: "orientation"]
            .flatMap(WorksheetPageSetup.Orientation.init(rawValue:)) ?? .default
        let paper = setupNode?[attribute: "paperSize"].flatMap(Int.init)
        let scale = setupNode?[attribute: "scale"].flatMap(Int.init)
        let fitW = setupNode?[attribute: "fitToWidth"].flatMap(Int.init)
        let fitH = setupNode?[attribute: "fitToHeight"].flatMap(Int.init)
        return WorksheetPageSetup(
            orientation: orient,
            paperSize: paper,
            scale: scale,
            fitToWidth: fitW,
            fitToHeight: fitH,
            margins: margins
        )
    }

    private static func readDataValidations(_ root: SwiftOfficeCore.XMLElement) -> [DataValidation] {
        guard let container = root.firstChild(localName: "dataValidations") else { return [] }
        return container.children(localName: "dataValidation").compactMap { node in
            let ranges = SpreadsheetXML.parseSqref(node[attribute: "sqref"])
            guard !ranges.isEmpty else { return nil }
            let vType = node[attribute: "type"]
                .flatMap(DataValidation.ValidationType.init(rawValue:)) ?? .none
            let op = node[attribute: "operator"].flatMap(DataValidation.Operator.init(rawValue:))
            let allowBlank = node[attribute: "allowBlank"].map(SpreadsheetXML.flag) ?? false
            let showInput = node[attribute: "showInputMessage"].map(SpreadsheetXML.flag) ?? false
            let showError = node[attribute: "showErrorMessage"].map(SpreadsheetXML.flag) ?? false
            let errStyle = node[attribute: "errorStyle"]
                .flatMap(DataValidation.ErrorStyle.init(rawValue:)) ?? .stop
            return DataValidation(
                ranges: ranges,
                type: vType,
                operator: op,
                allowBlank: allowBlank,
                showInputMessage: showInput,
                showErrorMessage: showError,
                errorStyle: errStyle,
                formula1: node.firstChild(localName: "formula1")?.textContent,
                formula2: node.firstChild(localName: "formula2")?.textContent,
                promptTitle: node[attribute: "promptTitle"],
                prompt: node[attribute: "prompt"],
                errorTitle: node[attribute: "errorTitle"],
                error: node[attribute: "error"]
            )
        }
    }

    private static func readConditionalFormats(
        _ root: SwiftOfficeCore.XMLElement,
        dxfStyles: [CellStyle],
        theme: [String]
    ) -> [ConditionalFormatRule] {
        var rules: [ConditionalFormatRule] = []
        for cfNode in root.children(localName: "conditionalFormatting") {
            let ranges = SpreadsheetXML.parseSqref(cfNode[attribute: "sqref"])
            guard !ranges.isEmpty else { continue }
            for ruleNode in cfNode.children(localName: "cfRule") {
                guard let rawType = ruleNode[attribute: "type"],
                      let rType = ConditionalFormatRule.RuleType(rawValue: rawType) else { continue }
                let priority = ruleNode[attribute: "priority"].flatMap(Int.init) ?? (rules.count + 1)
                let op = ruleNode[attribute: "operator"].flatMap(DataValidation.Operator.init(rawValue:))
                let formulas = ruleNode.children(localName: "formula").map(\.textContent)
                let dxfStyle = ruleNode[attribute: "dxfId"].flatMap(Int.init).flatMap {
                    dxfStyles.indices.contains($0) ? dxfStyles[$0] : nil
                }
                let colors = ruleNode.firstChild(localName: "colorScale")?
                    .children(localName: "color")
                    .compactMap { SpreadsheetStyles.resolveColor($0, theme: theme) } ?? []
                rules.append(ConditionalFormatRule(
                    ranges: ranges,
                    type: rType,
                    priority: priority,
                    operator: op,
                    formulas: formulas,
                    text: ruleNode[attribute: "text"],
                    rank: ruleNode[attribute: "rank"].flatMap(Int.init),
                    percent: SpreadsheetXML.flag(ruleNode[attribute: "percent"]),
                    bottom: SpreadsheetXML.flag(ruleNode[attribute: "bottom"]),
                    style: dxfStyle,
                    colorScaleColors: colors
                ))
            }
        }
        return rules
    }

    private static func cellValue(
        _ node: SwiftOfficeCore.XMLElement,
        strings: [String],
        isDateStyle: Bool,
        epoch1904: Bool
    ) throws -> CellValue {
        let value = node.firstChild(localName: "v")?.textContent ?? ""
        let invalid = SpreadsheetError.invalidCell(node[attribute: "r"] ?? "unknown")
        switch node[attribute: "t"] ?? "n" {
        case "s":
            guard let id = Int(value), strings.indices.contains(id) else { throw invalid }
            return .text(strings[id])
        case "inlineStr":
            return .text(node.firstChild(localName: "is").map(SpreadsheetXML.richString) ?? "")
        case "str":
            return .text(SpreadsheetXML.unescape(value))
        case "b":
            let lower = value.lowercased()
            guard lower == "0" || lower == "1" || lower == "true" || lower == "false" else { throw invalid }
            return .boolean(lower == "1" || lower == "true")
        case "e":
            return .error(value)
        case "d":
            guard let date = ExcelDateEngine.parseISO8601Date(value) else { throw invalid }
            return .date(date)
        case "n":
            guard !value.isEmpty else { return .blank }
            guard let number = Double(value), number.isFinite else { throw invalid }
            if isDateStyle, let date = SpreadsheetFormat.date(number, epoch1904: epoch1904) {
                return .date(date)
            }
            return .number(number)
        default:
            throw invalid
        }
    }
}
