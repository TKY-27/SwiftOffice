import Foundation
import SwiftOfficeCore

struct SpreadsheetSource: Sendable {
    let package: OPCPackage
    let workbookPath: String
    let stylePath: String?
    let themePalette: [String]
    let originals: [String: Worksheet]
    let epoch1904: Bool
    let limits: SecurityLimits
}

enum SpreadsheetXML {
    static let namespace = "http://schemas.openxmlformats.org/spreadsheetml/2006/main"
    static let drawingNamespace = "http://schemas.openxmlformats.org/drawingml/2006/spreadsheetDrawing"
    static let content = "application/vnd.openxmlformats-officedocument.spreadsheetml."

    static func flag(_ value: String?) -> Bool { value == "1" || value == "true" }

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

    // SpreadsheetML uses literal _xHHHH_ escapes for characters XML cannot represent.
    static func unescape(_ text: String) -> String {
        guard text.contains("_x") else { return text }
        var utf16 = [UInt16]()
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
        let literal = text.contains("_x") ? text.replacingOccurrences(
            of: "_(?=x[0-9A-Fa-f]{4}_)", with: "_x005F_", options: .regularExpression) : text
        var result = ""
        for scalar in literal.unicodeScalars {
            if scalar.value == 13 || !XMLWriter.isValidXMLScalar(scalar.value) {
                result += String(format: "_x%04X_", scalar.value)
            } else {
                result.unicodeScalars.append(scalar)
            }
        }
        return result
    }

    /// Translate relative A1 cell references in a shared formula from `anchor` to `target`.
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
                out.append(ch)
                i += 1
                while i < n {
                    out.append(chars[i])
                    if chars[i] == "\"" {
                        if i + 1 < n && chars[i + 1] == "\"" {
                            out.append(chars[i + 1])
                            i += 2
                            continue
                        }
                        i += 1
                        break
                    }
                    i += 1
                }
                continue
            }
            if ch == "'" {
                out.append(ch)
                i += 1
                while i < n {
                    out.append(chars[i])
                    if chars[i] == "'" {
                        if i + 1 < n && chars[i + 1] == "'" {
                            out.append(chars[i + 1])
                            i += 2
                            continue
                        }
                        i += 1
                        break
                    }
                    i += 1
                }
                continue
            }
            let prevIsIdent: Bool = {
                guard i > 0 else { return false }
                let p = chars[i - 1]
                return p.isLetter || p.isNumber || p == "_" || p == "." || p == "\\"
            }()
            if !prevIsIdent && (ch == "$" || ch.isASCII && ch.isLetter) {
                var j = i
                var colAbs = false
                if chars[j] == "$" {
                    colAbs = true
                    j += 1
                }
                let colStart = j
                while j < n && chars[j].isASCII && chars[j].isLetter {
                    j += 1
                }
                let colLen = j - colStart
                if (1...3).contains(colLen), j < n {
                    var rowAbs = false
                    let beforeRowDollar = j
                    if chars[j] == "$" {
                        rowAbs = true
                        j += 1
                    }
                    let rowStart = j
                    while j < n && chars[j].isASCII && chars[j].isNumber {
                        j += 1
                    }
                    let rowLen = j - rowStart
                    let nextChar: Character? = j < n ? chars[j] : nil
                    let validEnd = nextChar == nil
                        || !(nextChar!.isLetter || nextChar!.isNumber || nextChar == "_" || nextChar == "(" || nextChar == "!")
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
            out.append(ch)
            i += 1
        }
        return out
    }
}

extension Workbook {
    public init(data: Data, limits: SecurityLimits = .standard) throws {
        try self.init(package: OPCPackage(data: data, limits: limits), limits: limits)
    }

    package init(package: OPCPackage, limits: SecurityLimits) throws {
        let format = try package.officeFormat(allowMacroAndTemplateVariants: false)
        guard format == .xlsx else { throw SpreadsheetError.invalidWorkbook("Expected XLSX") }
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

        let relationships = package.relationships(for: path)
        func target(_ kind: String) throws -> String? {
            try relationships.first { $0.type.hasSuffix("/" + kind) }.map { try SpreadsheetXML.path($0, from: path) }
        }
        let themeRoot = try target("theme").flatMap { try? SpreadsheetXML.part(package, $0, limits) }
        let themePalette = SpreadsheetStyles.parseThemePalette(themeRoot)
        let stylePath = try target("styles")
        let styleRoot = try stylePath.map { try SpreadsheetXML.part(package, $0, limits) }
        let styles = SpreadsheetStyles.read(styleRoot, themePalette: themePalette)
        var strings = [String]()
        if let stringPath = try target("sharedStrings") {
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

        if let namesContainer = root.firstChild(localName: "definedNames") {
            for item in namesContainer.children(localName: "definedName") {
                guard !SpreadsheetXML.flag(item[attribute: "hidden"]),
                      let rawName = item[attribute: "name"], !rawName.isEmpty else { continue }
                var expr = item.textContent.trimmingCharacters(in: .whitespacesAndNewlines)
                if expr.hasPrefix("=") { expr.removeFirst() }
                guard !expr.isEmpty else { continue }
                if let localID = item[attribute: "localSheetId"].flatMap(Int.init),
                   sheets.indices.contains(localID) {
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
        for sheet in sheets {
            if let sp = sheet.sourcePath { originals[sp] = sheet }
        }
        source = SpreadsheetSource(
            package: package,
            workbookPath: path,
            stylePath: stylePath,
            themePalette: themePalette,
            originals: originals,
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
                if let fNode = cell.firstChild(localName: "f") {
                    let rawFormula = fNode.textContent
                    if fNode[attribute: "t"] == "shared", let si = fNode[attribute: "si"].flatMap(Int.init) {
                        if !rawFormula.isEmpty {
                            sharedFormulas[si] = (address, rawFormula)
                            formula = rawFormula
                        } else if let master = sharedFormulas[si] {
                            formula = SpreadsheetXML.shiftSharedFormula(
                                master.expression, from: master.anchor, to: address
                            )
                        }
                    } else if !rawFormula.isEmpty {
                        formula = rawFormula
                    }
                }
                let value = try cellValue(cell, strings: strings, style: style, epoch1904: epoch1904)
                if case .text(let string) = value { remaining -= string.utf8.count }
                guard remaining >= 0 else { throw OfficeError.securityLimitExceeded("Expanded spreadsheet strings") }
                result.cells[address] = Cell(value, style: style, formula: formula)
            }
        }

        if let merges = root.firstChild(localName: "mergeCells") {
            result.mergedRanges = try merges.children(localName: "mergeCell").map {
                try CellRange($0[attribute: "ref"] ?? "")
            }
        }

        let sheetRels = Dictionary(
            package.relationships(for: sheetPath).map { ($0.id, $0) },
            uniquingKeysWith: { a, _ in a }
        )

        if let hyperlinksNode = root.firstChild(localName: "hyperlinks") {
            for linkNode in hyperlinksNode.children(localName: "hyperlink") {
                guard let ref = linkNode[attribute: "ref"], let addr = try? CellAddress(ref) else { continue }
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
                    var existing = result.cells[addr] ?? Cell()
                    existing.hyperlink = target
                    result.cells[addr] = existing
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

    private static func cellValue(
        _ node: SwiftOfficeCore.XMLElement,
        strings: [String],
        style: CellStyle,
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
            guard ["0", "1", "true", "false"].contains(value) else { throw invalid }
            return .boolean(SpreadsheetXML.flag(value))
        case "e":
            return .error(value)
        case "d":
            let formatter = ISO8601DateFormatter()
            var timestamp = value
            if value.utf8.count == 10 {
                formatter.formatOptions = .withFullDate
            } else {
                let time = value.dropFirst(10)
                if !time.contains(where: { "Z+-".contains($0) }) { timestamp += "Z" }
                if time.contains(".") { formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds] }
            }
            guard let date = formatter.date(from: timestamp) else { throw invalid }
            return .date(date)
        case "n":
            guard !value.isEmpty else { return .blank }
            guard let number = Double(value), number.isFinite else { throw invalid }
            if SpreadsheetFormat.isDate(style.numberFormat),
               let date = SpreadsheetFormat.date(number, epoch1904: epoch1904) { return .date(date) }
            return .number(number)
        default:
            throw invalid
        }
    }
}
