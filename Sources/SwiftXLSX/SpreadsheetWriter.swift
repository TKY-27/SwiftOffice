import Foundation
import SwiftOfficeCore
import struct SwiftOfficeCore.XMLElement
import struct SwiftOfficeCore.XMLDocument

extension Workbook {
    /// Save a SpreadsheetML package. Original, unrelated parts and unchanged cell XML are retained.
    public func data() throws -> Data {
        try data(deterministicTimestamps: true, limits: source?.limits ?? .standard)
    }

    package func data(deterministicTimestamps: Bool, limits: SecurityLimits) throws -> Data {
        try validateWorkbook()
        var package = source?.package ?? OPCPackage()
        let path = source?.workbookPath ?? "/xl/workbook.xml"
        var root = try package.xmlPart(path, limits: limits)?.root ?? XMLElement("workbook")
        if root[attribute: "xmlns"] == nil { root[attribute: "xmlns"] = SpreadsheetXML.namespace }
        if root[attribute: "xmlns:r"] == nil { root[attribute: "xmlns:r"] = OPCNamespaces.relationships }
        if source == nil {
            package.addRelationship(from: "/", type: OPCRelationshipTypes.officeDocument, target: "xl/workbook.xml")
        }
        var properties = root.firstChild(localName: "workbookPr") ?? XMLElement("workbookPr")
        properties[attribute: "date1904"] = uses1904DateSystem ? "1" : "0"
        root.replaceSpreadsheetChild("workbookPr", with: properties, after: ["fileVersion", "fileSharing"])
        let oldSheets = root.firstChild(localName: "sheets")?.children(localName: "sheet") ?? []
        var oldNodes: [String: XMLElement] = [:]
        var usedIDs = Set<Int>()
        for node in oldSheets {
            if let rid = node.attribute(localName: "id") { oldNodes[rid] = node }
            if let id = node[attribute: "sheetId"].flatMap(Int.init) { usedIDs.insert(id) }
        }
        var originalRIDs: [String: String] = [:]
        for rel in package.relationships(for: path) where !rel.isExternal && rel.type.hasSuffix("/worksheet") {
            originalRIDs[OPCPackage.resolveTarget(rel.target, relativeTo: path)] = rel.id
        }
        let retained = Set(sheets.compactMap(\.sourcePath))
        var removed = Set<String>()
        for (part, rid) in originalRIDs where !retained.contains(part) {
            package.parts[part] = nil
            package.overrideContentTypes[part] = nil
            package.relationshipsByPart[part] = nil
            removed.insert(rid)
        }
        // A stale calculation chain can refer to deleted formulas. Ask Excel to rebuild it on open.
        for rel in package.relationships(for: path) where rel.type.hasSuffix("/calcChain") {
            if !rel.isExternal {
                let part = OPCPackage.resolveTarget(rel.target, relativeTo: path)
                package.parts[part] = nil
                package.overrideContentTypes[part] = nil
            }
            removed.insert(rel.id)
        }
        package.relationshipsByPart[path]?.removeAll { removed.contains($0.id) }
        let stylePath = source?.stylePath ?? "/xl/styles.xml"
        if source?.stylePath == nil {
            package.addRelationship(from: path, type: OPCNamespaces.relationships + "/styles",
                                    target: OPCPackage.relativeTarget(to: stylePath, from: path))
        }
        var styles = SpreadsheetStyles(try package.xmlPart(stylePath, limits: limits)?.root)
        var nodes = [XMLElement]()
        var nextID = 1
        var usedPaths = Set<String>()
        for sheet in sheets {
            var node: XMLElement
            let part: String
            if let original = sheet.sourcePath, let rid = originalRIDs[original],
               let old = oldNodes[rid], !usedPaths.contains(original) {
                node = old
                part = original
            } else {
                while usedIDs.contains(nextID) || package.parts["/xl/worksheets/sheet\(nextID).xml"] != nil {
                    nextID += 1
                }
                part = "/xl/worksheets/sheet\(nextID).xml"
                let rid = package.addRelationship(from: path, type: OPCNamespaces.relationships + "/worksheet",
                                                   target: OPCPackage.relativeTarget(to: part, from: path))
                node = XMLElement("sheet", [("sheetId", String(nextID)), ("r:id", rid)])
                usedIDs.insert(nextID)
            }
            usedPaths.insert(part)
            node[attribute: "name"] = sheet.name
            node[attribute: "state"] = sheet.isHidden ? (node[attribute: "state"] == "veryHidden" ? "veryHidden" : "hidden") : nil
            nodes.append(node)
            let oldRoot = try package.xmlPart(part, limits: limits)?.root
            let xml = try sheet.xml(original: source?.originals[part], root: oldRoot, styles: &styles,
                                    epoch1904: uses1904DateSystem, sameEpoch: source?.epoch1904 == uses1904DateSystem)
            try package.setXMLPart(part, contentType: SpreadsheetXML.content + "worksheet+xml", document: XMLDocument(root: xml))
        }
        root.replaceSpreadsheetChild("sheets", with: XMLElement("sheets", elements: nodes),
                                     after: ["fileVersion", "fileSharing", "workbookPr", "workbookProtection", "bookViews"])
        var calc = root.firstChild(localName: "calcPr") ?? XMLElement("calcPr")
        calc[attribute: "fullCalcOnLoad"] = "1"
        root.replaceSpreadsheetChild("calcPr", with: calc,
            after: ["fileVersion", "fileSharing", "workbookPr", "workbookProtection", "bookViews", "sheets",
                    "functionGroups", "externalReferences", "definedNames"])
        try package.setXMLPart(path, contentType: SpreadsheetXML.content + "sheet.main+xml", document: XMLDocument(root: root))
        try package.setXMLPart(stylePath, contentType: SpreadsheetXML.content + "styles+xml", document: styles.document())
        return try package.serialize(deterministicTimestamps: deterministicTimestamps, limits: limits)
    }

    private func validateWorkbook() throws {
        guard sheets.contains(where: { !$0.isHidden }) else {
            throw SpreadsheetError.invalidWorkbook("At least one visible worksheet is required")
        }
        var names = Set<String>()
        for sheet in sheets {
            let name = sheet.name
            guard !name.isEmpty, name.utf16.count <= 31, !name.hasPrefix("'"), !name.hasSuffix("'"),
                  name.rangeOfCharacter(from: CharacterSet(charactersIn: "[]:*?/\\\r\n")) == nil,
                  names.insert(name.lowercased()).inserted else { throw SpreadsheetError.invalidSheetName(name) }
        }
    }
}

extension Worksheet {
    fileprivate func xml(original: Worksheet?, root: XMLElement?, styles: inout SpreadsheetStyles,
                         epoch1904: Bool, sameEpoch: Bool) throws -> XMLElement {
        var root = root ?? XMLElement("worksheet")
        if root[attribute: "xmlns"] == nil { root[attribute: "xmlns"] = SpreadsheetXML.namespace }
        var oldRows = [Int: XMLElement]()
        var previous = 0
        for row in root.firstChild(localName: "sheetData")?.children(localName: "row") ?? [] {
            previous = row[attribute: "r"].flatMap(Int.init) ?? previous + 1
            oldRows[previous] = row
        }
        let grouped = Dictionary(grouping: cells.keys, by: \.row)
        let indices = Set(grouped.keys).union(oldRows.keys).union(rowHeights.keys).union(hiddenRows)
        var rows = [XMLElement]()
        for index in indices.sorted() {
            guard (1...CellAddress.maxRow).contains(index) else { throw SpreadsheetError.invalidAddress(String(index)) }
            var row = oldRows[index] ?? XMLElement("row")
            row[attribute: "r"] = String(index)
            row[attribute: "spans"] = nil
            row[attribute: "hidden"] = hiddenRows.contains(index) ? "1" : nil
            if let height = rowHeights[index] {
                guard (0...409.5).contains(height) else { throw SpreadsheetError.invalidCell("Invalid row height") }
                row[attribute: "ht"] = String(height)
                row[attribute: "customHeight"] = "1"
            } else {
                row[attribute: "ht"] = nil
                row[attribute: "customHeight"] = nil
            }
            var oldCells = [CellAddress: XMLElement]()
            var last = 0
            for cell in row.children(localName: "c") {
                let address = try cell[attribute: "r"].map { try CellAddress($0) } ?? CellAddress(row: index, column: last + 1)
                oldCells[address] = cell
                last = address.column
            }
            let extra = row.elementChildren.filter { $0.localName != "c" }
            row.children = []
            for address in (grouped[index] ?? []).sorted() {
                guard let cell = cells[address] else { continue }
                let old = original?.cells[address]
                if var node = oldCells[address], old == cell, sameEpoch {
                    node[attribute: "r"] = address.description
                    row.append(node)
                } else {
                    let oldStyle = old?.style == cell.style ? oldCells[address]?[attribute: "s"] : nil
                    row.append(try cell.xml(address, styles: &styles, epoch1904: epoch1904, previousStyle: oldStyle))
                }
            }
            for node in extra { row.append(node) }
            rows.append(row)
        }
        let beforeData = ["sheetPr", "dimension", "sheetViews", "sheetFormatPr", "cols"]
        root.replaceSpreadsheetChild("sheetData", with: XMLElement("sheetData", elements: rows), after: beforeData)
        let rowMax = max(cells.keys.map(\.row).max() ?? 1, mergedRanges.map(\.end.row).max() ?? 1)
        let colMax = max(cells.keys.map(\.column).max() ?? 1, mergedRanges.map(\.end.column).max() ?? 1)
        let end = try CellAddress(row: rowMax, column: colMax)
        root.replaceSpreadsheetChild("dimension", with: XMLElement("dimension", [("ref", "A1:\(end)")]), after: ["sheetPr"])
        if original?.columnWidths != columnWidths || original?.hiddenColumns != hiddenColumns {
            var columns = [XMLElement]()
            for index in Set(columnWidths.keys).union(hiddenColumns).sorted() {
                guard (1...CellAddress.maxColumn).contains(index) else { throw SpreadsheetError.invalidAddress(String(index)) }
                var node = XMLElement("col", [("min", String(index)), ("max", String(index))])
                if let width = columnWidths[index] {
                    guard (0...255).contains(width) else { throw SpreadsheetError.invalidCell("Invalid column width") }
                    node[attribute: "width"] = String(width)
                    node[attribute: "customWidth"] = "1"
                }
                if hiddenColumns.contains(index) { node[attribute: "hidden"] = "1" }
                columns.append(node)
            }
            root.replaceSpreadsheetChild("cols", with: columns.isEmpty ? nil : XMLElement("cols", elements: columns),
                                         after: beforeData)
        }
        if original?.mergedRanges != mergedRanges {
            let nodes = mergedRanges.map { XMLElement("mergeCell", [("ref", $0.description)]) }
            let merges = XMLElement("mergeCells", [("count", String(nodes.count))], elements: nodes)
            root.replaceSpreadsheetChild("mergeCells", with: nodes.isEmpty ? nil : merges, after: beforeData + [
                "sheetData", "sheetCalcPr", "sheetProtection", "protectedRanges", "scenarios", "autoFilter", "sortState",
                "dataConsolidate", "customSheetViews"
            ])
        }
        return root
    }
}

private extension Cell {
    func xml(_ address: CellAddress, styles: inout SpreadsheetStyles, epoch1904: Bool,
             previousStyle: String?) throws -> XMLElement {
        var result = XMLElement("c", [("r", address.description)])
        let needsDateStyle: Bool
        if case .date = value { needsDateStyle = !SpreadsheetFormat.isDate(style.numberFormat) }
        else { needsDateStyle = false }
        let id = try (needsDateStyle ? nil : previousStyle) ?? String(styles.id(for: self))
        if id != "0" { result[attribute: "s"] = id }
        if let formula {
            let expression = formula.hasPrefix("=") ? String(formula.dropFirst()) : formula
            guard !expression.isEmpty, expression.utf16.count <= 8192 else {
                throw SpreadsheetError.invalidCell("Invalid formula at \(address)")
            }
            result.append(XMLElement("f", text: expression))
        }
        switch value {
        case .blank: break
        case .text(let text):
            guard text.utf16.count <= 32_767 else { throw SpreadsheetError.invalidCell("Text too long at \(address)") }
            let escaped = SpreadsheetXML.escape(text)
            if formula == nil {
                result[attribute: "t"] = "inlineStr"
                result.append(XMLElement("is", elements: [XMLElement("t", [("xml:space", "preserve")], text: escaped)]))
            } else {
                result[attribute: "t"] = "str"
                result.append(XMLElement("v", text: escaped))
            }
        case .number(let number):
            guard number.isFinite else { throw SpreadsheetError.invalidCell(address.description) }
            result.append(XMLElement("v", text: SpreadsheetFormat.general(number)))
        case .boolean(let flag):
            result[attribute: "t"] = "b"
            result.append(XMLElement("v", text: flag ? "1" : "0"))
        case .date(let date):
            let serial = SpreadsheetFormat.serial(date, epoch1904: epoch1904)
            guard serial.isFinite else { throw SpreadsheetError.invalidCell(address.description) }
            result.append(XMLElement("v", text: String(serial)))
        case .error(let message):
            result[attribute: "t"] = "e"
            result.append(XMLElement("v", text: message))
        }
        return result
    }
}
