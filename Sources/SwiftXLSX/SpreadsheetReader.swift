import Foundation
import SwiftOfficeCore
import struct SwiftOfficeCore.XMLElement
import struct SwiftOfficeCore.XMLDocument

struct SpreadsheetSource: Sendable {
    let package: OPCPackage
    let workbookPath: String
    let stylePath: String?
    let originals: [String: Worksheet]
    let epoch1904: Bool
    let limits: SecurityLimits
}

enum SpreadsheetXML {
    static let namespace = "http://schemas.openxmlformats.org/spreadsheetml/2006/main"
    static let content = "application/vnd.openxmlformats-officedocument.spreadsheetml."

    static func flag(_ value: String?) -> Bool { value == "1" || value == "true" }

    static func part(_ package: OPCPackage, _ path: String, _ limits: SecurityLimits) throws -> XMLElement {
        guard let doc = try package.xmlPart(path, limits: limits) else { throw OfficeError.missingRequiredPart(path) }
        return doc.root
    }

    static func path(_ relationship: OPCRelationship, from source: String) throws -> String {
        guard !relationship.isExternal, !relationship.target.contains("://") else {
            throw SpreadsheetError.invalidWorkbook("Expected an internal part for \(relationship.id)")
        }
        return OPCPackage.resolveTarget(relationship.target, relativeTo: source)
    }

    static func richString(_ element: XMLElement) -> String {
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
}

extension Workbook {
    public init(data: Data, limits: SecurityLimits = .standard) throws {
        try self.init(package: OPCPackage(data: data, limits: limits), limits: limits)
    }

    package init(package: OPCPackage, limits: SecurityLimits) throws {
        guard try package.officeFormat() == .xlsx else { throw SpreadsheetError.invalidWorkbook("Expected XLSX") }
        guard let main = package.relationships(for: "/").first(where: { $0.type.hasSuffix("/officeDocument") })
        else { throw OfficeError.missingRequiredPart("officeDocument") }
        let path = try SpreadsheetXML.path(main, from: "/")
        let root = try SpreadsheetXML.part(package, path, limits)
        guard root.localName == "workbook", let list = root.firstChild(localName: "sheets") else {
            throw SpreadsheetError.invalidWorkbook("Expected SpreadsheetML workbook and sheets")
        }
        uses1904DateSystem = SpreadsheetXML.flag(root.firstChild(localName: "workbookPr")?[attribute: "date1904"])
        let relationships = package.relationships(for: path)
        func target(_ kind: String) throws -> String? {
            try relationships.first { $0.type.hasSuffix("/" + kind) }.map { try SpreadsheetXML.path($0, from: path) }
        }
        let stylePath = try target("styles")
        let styleRoot = try stylePath.map { try SpreadsheetXML.part(package, $0, limits) }
        let styles = SpreadsheetStyles.read(styleRoot)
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
            var sheet = try Worksheet.read(sheetRoot, name: name, styles: styles, strings: strings,
                                           epoch1904: uses1904DateSystem, remaining: &remaining)
            sheet.isHidden = ["hidden", "veryHidden"].contains(node[attribute: "state"] ?? "")
            sheet.sourcePath = sheetPath
            if let id = sheetRoot.firstChild(localName: "drawing")?.attribute(localName: "id") {
                drawingIDs[sheets.count] = id
            }
            originals[sheetPath] = sheet
            sheets.append(sheet)
        }
        guard !sheets.isEmpty else { throw SpreadsheetError.invalidWorkbook("No worksheets") }
        if !drawingIDs.isEmpty {
            let references = WorksheetReferences(sheets: sheets, limits: limits)
            for index in drawingIDs.keys.sorted() {
                guard let id = drawingIDs[index] else { continue }
                try sheets[index].readDrawings(id: id, package: package, references: references,
                                               limits: limits, remaining: &remaining)
            }
        }
        source = SpreadsheetSource(package: package, workbookPath: path, stylePath: stylePath,
                                   originals: originals, epoch1904: uses1904DateSystem, limits: limits)
    }
}

extension Worksheet {
    static func read(_ root: XMLElement, name: String, styles: [CellStyle], strings: [String],
                     epoch1904: Bool, remaining: inout Int) throws -> Worksheet {
        guard root.localName == "worksheet", let data = root.firstChild(localName: "sheetData") else {
            throw SpreadsheetError.invalidWorkbook("Expected worksheet and sheetData")
        }
        var result = Worksheet(name: name)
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
                let formula = cell.firstChild(localName: "f")?.textContent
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
        return result
    }

    private static func cellValue(_ node: XMLElement, strings: [String], style: CellStyle,
                                  epoch1904: Bool) throws -> CellValue {
        let value = node.firstChild(localName: "v")?.textContent ?? ""
        let invalid = SpreadsheetError.invalidCell(node[attribute: "r"] ?? "unknown")
        switch node[attribute: "t"] ?? "n" {
        case "s":
            guard let id = Int(value), strings.indices.contains(id) else { throw invalid }
            return .text(strings[id])
        case "inlineStr":
            return .text(node.firstChild(localName: "is").map(SpreadsheetXML.richString) ?? "")
        case "str": return .text(SpreadsheetXML.unescape(value))
        case "b":
            guard ["0", "1", "true", "false"].contains(value) else { throw invalid }
            return .boolean(SpreadsheetXML.flag(value))
        case "e": return .error(value)
        case "d":
            let formatter = ISO8601DateFormatter()
            // SpreadsheetML can omit a time zone. Keep Excel's wall-clock time in UTC.
            // A date-only formatter may silently discard a trailing time component.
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
        default: throw invalid
        }
    }
}
