import Foundation
import SwiftOfficeCore
import SwiftOfficeRender

extension Workbook {
    /// Save a SpreadsheetML package. Original, unrelated parts and unchanged cell XML are retained.
    public func data() throws -> Data {
        try data(deterministicTimestamps: true, limits: source?.limits ?? .standard)
    }

    package func data(deterministicTimestamps: Bool, limits: SecurityLimits) throws -> Data {
        try validateWorkbook()
        var package = source?.package ?? OPCPackage()
        let path = source?.workbookPath ?? "/xl/workbook.xml"
        var root = try package.xmlPart(path, limits: limits)?.root ?? SwiftOfficeCore.XMLElement("workbook")
        if root[attribute: "xmlns"] == nil { root[attribute: "xmlns"] = SpreadsheetXML.namespace }
        if root[attribute: "xmlns:r"] == nil { root[attribute: "xmlns:r"] = OPCNamespaces.relationships }
        if source == nil {
            package.addRelationship(from: "/", type: OPCRelationshipTypes.officeDocument, target: "xl/workbook.xml")
        }
        let hadProperties = !((try? package.readDocumentProperties(limits: limits))?.isEmpty ?? true)
        if !properties.isEmpty || hadProperties {
            try package.writeDocumentProperties(properties)
        }
        var wbPr = root.firstChild(localName: "workbookPr") ?? SwiftOfficeCore.XMLElement("workbookPr")
        wbPr[attribute: "date1904"] = uses1904DateSystem ? "1" : "0"
        root.replaceSpreadsheetChild("workbookPr", with: wbPr, after: ["fileVersion", "fileSharing"])
        let oldSheets = root.firstChild(localName: "sheets")?.children(localName: "sheet") ?? []
        var oldNodes: [String: SwiftOfficeCore.XMLElement] = [:]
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
            package.addRelationship(
                from: path,
                type: OPCNamespaces.relationships + "/styles",
                target: OPCPackage.relativeTarget(to: stylePath, from: path)
            )
        }
        let themePalette = source?.themePalette ?? SpreadsheetStyles.defaultThemePalette
        var styles = SpreadsheetStyles(try package.xmlPart(stylePath, limits: limits)?.root, themePalette: themePalette)
        var nodes = [SwiftOfficeCore.XMLElement]()
        var nextID = 1
        var usedPaths = Set<String>()
        var nextTableID = 1
        while package.parts["/xl/tables/table\(nextTableID).xml"] != nil { nextTableID += 1 }
        var nextMediaID = 1
        var nextChartID = 1
        var nextDrawingID = 1
        while package.parts["/xl/drawings/drawing\(nextDrawingID).xml"] != nil { nextDrawingID += 1 }
        var nextCommentsID = 1
        while package.parts["/xl/comments\(nextCommentsID).xml"] != nil { nextCommentsID += 1 }

        for sheet in sheets {
            var node: SwiftOfficeCore.XMLElement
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
                let rid = package.addRelationship(
                    from: path,
                    type: OPCNamespaces.relationships + "/worksheet",
                    target: OPCPackage.relativeTarget(to: part, from: path)
                )
                node = SwiftOfficeCore.XMLElement("sheet", [("sheetId", String(nextID)), ("r:id", rid)])
                usedIDs.insert(nextID)
            }
            usedPaths.insert(part)
            node[attribute: "name"] = sheet.name
            node[attribute: "state"] = sheet.isHidden
                ? (node[attribute: "state"] == "veryHidden" ? "veryHidden" : "hidden")
                : nil
            nodes.append(node)
            let oldRoot = try package.xmlPart(part, limits: limits)?.root
            let originalSheet = source?.originals[part]
            let xml = try sheet.writeWorksheetParts(
                part: part,
                original: originalSheet,
                root: oldRoot,
                package: &package,
                styles: &styles,
                epoch1904: uses1904DateSystem,
                sameEpoch: source?.epoch1904 == uses1904DateSystem,
                limits: limits,
                nextTableID: &nextTableID,
                nextMediaID: &nextMediaID,
                nextChartID: &nextChartID,
                nextDrawingID: &nextDrawingID,
                nextCommentsID: &nextCommentsID
            )
            try package.setXMLPart(
                part,
                contentType: SpreadsheetXML.content + "worksheet+xml",
                document: SwiftOfficeCore.XMLDocument(root: xml)
            )
        }
        root.replaceSpreadsheetChild(
            "sheets",
            with: SwiftOfficeCore.XMLElement("sheets", elements: nodes),
            after: ["fileVersion", "fileSharing", "workbookPr", "workbookProtection", "bookViews"]
        )

        var definedNameElements: [SwiftOfficeCore.XMLElement] = []
        for key in definedNames.keys.sorted() {
            if let expr = definedNames[key], !expr.isEmpty {
                let clean = expr.hasPrefix("=") ? String(expr.dropFirst()) : expr
                definedNameElements.append(SwiftOfficeCore.XMLElement("definedName", [("name", key)], text: clean))
            }
        }
        for (sheetIdx, sheet) in sheets.enumerated() {
            for key in sheet.definedNames.keys.sorted() {
                if let expr = sheet.definedNames[key], !expr.isEmpty {
                    let clean = expr.hasPrefix("=") ? String(expr.dropFirst()) : expr
                    definedNameElements.append(
                        SwiftOfficeCore.XMLElement("definedName", [("name", key), ("localSheetId", String(sheetIdx))], text: clean)
                    )
                }
            }
        }
        root.replaceSpreadsheetChild(
            "definedNames",
            with: definedNameElements.isEmpty ? nil : SwiftOfficeCore.XMLElement("definedNames", elements: definedNameElements),
            after: [
                "fileVersion", "fileSharing", "workbookPr", "workbookProtection",
                "bookViews", "sheets", "functionGroups", "externalReferences"
            ]
        )

        var calc = root.firstChild(localName: "calcPr") ?? SwiftOfficeCore.XMLElement("calcPr")
        calc[attribute: "fullCalcOnLoad"] = "1"
        root.replaceSpreadsheetChild(
            "calcPr",
            with: calc,
            after: [
                "fileVersion", "fileSharing", "workbookPr", "workbookProtection", "bookViews",
                "sheets", "functionGroups", "externalReferences", "definedNames"
            ]
        )
        try package.setXMLPart(
            path,
            contentType: SpreadsheetXML.content + "sheet.main+xml",
            document: SwiftOfficeCore.XMLDocument(root: root)
        )
        try package.setXMLPart(
            stylePath,
            contentType: SpreadsheetXML.content + "styles+xml",
            document: styles.document()
        )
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
    // swiftlint:disable:next function_parameter_count
    fileprivate func writeWorksheetParts(
        part: String,
        original: Worksheet?,
        root: SwiftOfficeCore.XMLElement?,
        package: inout OPCPackage,
        styles: inout SpreadsheetStyles,
        epoch1904: Bool,
        sameEpoch: Bool,
        limits: SecurityLimits,
        nextTableID: inout Int,
        nextMediaID: inout Int,
        nextChartID: inout Int,
        nextDrawingID: inout Int,
        nextCommentsID: inout Int
    ) throws -> SwiftOfficeCore.XMLElement {
        var root = root ?? SwiftOfficeCore.XMLElement("worksheet")
        if root[attribute: "xmlns"] == nil { root[attribute: "xmlns"] = SpreadsheetXML.namespace }
        if root[attribute: "xmlns:r"] == nil { root[attribute: "xmlns:r"] = OPCNamespaces.relationships }

        // 1. sheetPr (tabColor)
        if original?.tabColor != tabColor {
            if let tabColor {
                var sheetPr = root.firstChild(localName: "sheetPr") ?? SwiftOfficeCore.XMLElement("sheetPr")
                let argb = try SpreadsheetStyles.argb(tabColor)
                sheetPr.replaceSpreadsheetChild("tabColor", with: SwiftOfficeCore.XMLElement("tabColor", [("rgb", argb)]), after: [])
                root.replaceSpreadsheetChild("sheetPr", with: sheetPr, after: [])
            } else if var sheetPr = root.firstChild(localName: "sheetPr") {
                sheetPr.replaceSpreadsheetChild("tabColor", with: nil, after: [])
                root.replaceSpreadsheetChild("sheetPr", with: sheetPr.children.isEmpty ? nil : sheetPr, after: [])
            }
        }

        // 2. sheetViews (freezePane)
        if original?.freezePane != freezePane {
            if let fp = freezePane, fp.frozenRows > 0 || fp.frozenColumns > 0 {
                let topLeft = CellAddress(uncheckedRow: fp.frozenRows + 1, column: fp.frozenColumns + 1)
                let activePane: String
                if fp.frozenRows > 0 && fp.frozenColumns > 0 {
                    activePane = "bottomRight"
                } else if fp.frozenRows > 0 {
                    activePane = "bottomLeft"
                } else {
                    activePane = "topRight"
                }
                var paneAttrs: [(String, String)] = []
                if fp.frozenColumns > 0 { paneAttrs.append(("xSplit", String(fp.frozenColumns))) }
                if fp.frozenRows > 0 { paneAttrs.append(("ySplit", String(fp.frozenRows))) }
                paneAttrs.append(("topLeftCell", topLeft.description))
                paneAttrs.append(("activePane", activePane))
                paneAttrs.append(("state", "frozen"))
                let view = SwiftOfficeCore.XMLElement("sheetView", [("workbookViewId", "0")], elements: [
                    SwiftOfficeCore.XMLElement("pane", paneAttrs),
                    SwiftOfficeCore.XMLElement("selection", [
                        ("pane", activePane),
                        ("activeCell", topLeft.description),
                        ("sqref", topLeft.description)
                    ])
                ])
                root.replaceSpreadsheetChild(
                    "sheetViews",
                    with: SwiftOfficeCore.XMLElement("sheetViews", elements: [view]),
                    after: ["sheetPr", "dimension"]
                )
            } else if var views = root.firstChild(localName: "sheetViews"),
                      var view = views.firstChild(localName: "sheetView") {
                view.replaceSpreadsheetChild("pane", with: nil, after: [])
                views.replaceSpreadsheetChild("sheetView", with: view, after: [])
                root.replaceSpreadsheetChild("sheetViews", with: views, after: ["sheetPr", "dimension"])
            }
        }

        // 3. sheetData
        var oldRows = [Int: SwiftOfficeCore.XMLElement]()
        var previous = 0
        for row in root.firstChild(localName: "sheetData")?.children(localName: "row") ?? [] {
            previous = row[attribute: "r"].flatMap(Int.init) ?? previous + 1
            oldRows[previous] = row
        }
        let grouped = Dictionary(grouping: cells.keys, by: \.row)
        let indices = Set(grouped.keys).union(oldRows.keys).union(rowHeights.keys).union(hiddenRows)
        var rows = [SwiftOfficeCore.XMLElement]()
        for index in indices.sorted() {
            guard (1...CellAddress.maxRow).contains(index) else { throw SpreadsheetError.invalidAddress(String(index)) }
            var row = oldRows[index] ?? SwiftOfficeCore.XMLElement("row")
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
            var oldCells = [CellAddress: SwiftOfficeCore.XMLElement]()
            var last = 0
            for cell in row.children(localName: "c") {
                let address = try cell[attribute: "r"].map { try CellAddress($0) }
                    ?? CellAddress(row: index, column: last + 1)
                oldCells[address] = cell
                last = address.column
            }
            let extra = row.elementChildren.filter { $0.localName != "c" }
            row.children = []
            for address in (grouped[index] ?? []).sorted() {
                guard let cell = cells[address] else { continue }
                let old = original?.cells[address]
                if var node = oldCells[address], old == cell, sameEpoch,
                   node.firstChild(localName: "f")?[attribute: "t"] != "shared" {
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
        root.replaceSpreadsheetChild("sheetData", with: SwiftOfficeCore.XMLElement("sheetData", elements: rows), after: beforeData)
        let rowMax = max(cells.keys.map(\.row).max() ?? 1, mergedRanges.map(\.end.row).max() ?? 1)
        let colMax = max(cells.keys.map(\.column).max() ?? 1, mergedRanges.map(\.end.column).max() ?? 1)
        let end = try CellAddress(row: rowMax, column: colMax)
        root.replaceSpreadsheetChild("dimension", with: SwiftOfficeCore.XMLElement("dimension", [("ref", "A1:\(end)")]), after: ["sheetPr"])

        // 4. cols
        if original?.columnWidths != columnWidths || original?.hiddenColumns != hiddenColumns {
            var columns = [SwiftOfficeCore.XMLElement]()
            for index in Set(columnWidths.keys).union(hiddenColumns).sorted() {
                guard (1...CellAddress.maxColumn).contains(index) else {
                    throw SpreadsheetError.invalidAddress(String(index))
                }
                var node = SwiftOfficeCore.XMLElement("col", [("min", String(index)), ("max", String(index))])
                if let width = columnWidths[index] {
                    guard (0...255).contains(width) else { throw SpreadsheetError.invalidCell("Invalid column width") }
                    node[attribute: "width"] = String(width)
                    node[attribute: "customWidth"] = "1"
                }
                if hiddenColumns.contains(index) { node[attribute: "hidden"] = "1" }
                columns.append(node)
            }
            root.replaceSpreadsheetChild(
                "cols",
                with: columns.isEmpty ? nil : SwiftOfficeCore.XMLElement("cols", elements: columns),
                after: ["sheetPr", "dimension", "sheetViews", "sheetFormatPr"]
            )
        }

        // 5. autoFilter
        let beforeAutoFilter = beforeData + [
            "sheetData", "sheetCalcPr", "sheetProtection", "protectedRanges", "scenarios"
        ]
        if original?.autoFilterRange != autoFilterRange {
            let afNode = autoFilterRange.map { SwiftOfficeCore.XMLElement("autoFilter", [("ref", $0.description)]) }
            root.replaceSpreadsheetChild("autoFilter", with: afNode, after: beforeAutoFilter)
        }

        // 6. mergeCells
        let beforeMerges = beforeAutoFilter + [
            "autoFilter", "sortState", "dataConsolidate", "customSheetViews"
        ]
        if original?.mergedRanges != mergedRanges {
            let mergeNodes = mergedRanges.map { SwiftOfficeCore.XMLElement("mergeCell", [("ref", $0.description)]) }
            let merges = SwiftOfficeCore.XMLElement("mergeCells", [("count", String(mergeNodes.count))], elements: mergeNodes)
            root.replaceSpreadsheetChild("mergeCells", with: mergeNodes.isEmpty ? nil : merges, after: beforeMerges)
        }

        // 7. hyperlinks
        let beforeHyperlinks = beforeMerges + [
            "mergeCells", "phoneticPr", "conditionalFormatting", "dataValidations"
        ]
        let oldLinks = original?.cells.compactMapValues(\.hyperlink) ?? [:]
        let newLinks = cells.compactMapValues(\.hyperlink)
        if oldLinks != newLinks {
            package.relationshipsByPart[OPCPackage.normalizePartPath(part)]?.removeAll {
                $0.type.hasSuffix("/hyperlink")
            }
            var linkNodes = [SwiftOfficeCore.XMLElement]()
            for addr in newLinks.keys.sorted() {
                guard let target = newLinks[addr], !target.isEmpty else { continue }
                if target.contains("://") || target.lowercased().hasPrefix("mailto:") {
                    let rid = package.addRelationship(
                        from: part,
                        type: OPCRelationshipTypes.hyperlink,
                        target: target,
                        isExternal: true
                    )
                    linkNodes.append(SwiftOfficeCore.XMLElement("hyperlink", [("ref", addr.description), ("r:id", rid)]))
                } else {
                    linkNodes.append(SwiftOfficeCore.XMLElement("hyperlink", [("ref", addr.description), ("location", target)]))
                }
            }
            root.replaceSpreadsheetChild(
                "hyperlinks",
                with: linkNodes.isEmpty ? nil : SwiftOfficeCore.XMLElement("hyperlinks", elements: linkNodes),
                after: beforeHyperlinks
            )
        }

        let beforeDrawing = beforeHyperlinks + [
            "hyperlinks", "printOptions", "pageMargins", "pageSetup", "headerFooter",
            "rowBreaks", "colBreaks", "customProperties", "cellWatches", "ignoredErrors", "smartTags"
        ]

        // 8. drawings (pictures & charts)
        let drawingsModified = drawings.contains(where: \.isAuthored)
            || (original != nil && drawings.count != original!.drawings.count)
        if drawingsModified {
            // Remove old drawing relationships from worksheet if replacing
            let normPart = OPCPackage.normalizePartPath(part)
            package.relationshipsByPart[normPart]?.removeAll { $0.type.hasSuffix("/drawing") }
            if drawings.isEmpty {
                root.replaceSpreadsheetChild("drawing", with: nil, after: beforeDrawing)
            } else {
                while package.parts["/xl/drawings/drawing\(nextDrawingID).xml"] != nil { nextDrawingID += 1 }
                let drawingPart = "/xl/drawings/drawing\(nextDrawingID).xml"
                nextDrawingID += 1
                let drawingDoc = try writeDrawingPart(
                    drawingPart: drawingPart,
                    package: &package,
                    limits: limits,
                    nextMediaID: &nextMediaID,
                    nextChartID: &nextChartID
                )
                try package.setXMLPart(
                    drawingPart,
                    contentType: "application/vnd.openxmlformats-officedocument.drawing+xml",
                    document: drawingDoc
                )
                let rid = package.addRelationship(
                    from: part,
                    type: OPCNamespaces.relationships + "/drawing",
                    target: OPCPackage.relativeTarget(to: drawingPart, from: part)
                )
                root.replaceSpreadsheetChild(
                    "drawing",
                    with: SwiftOfficeCore.XMLElement("drawing", [("r:id", rid)]),
                    after: beforeDrawing
                )
            }
        }

        // 9. comments + VML legacyDrawing
        let beforeLegacyDrawing = beforeDrawing + ["drawing"]
        if original?.comments != comments {
            let normPart = OPCPackage.normalizePartPath(part)
            package.relationshipsByPart[normPart]?.removeAll {
                $0.type.hasSuffix("/comments") || $0.type.hasSuffix("/vmlDrawing")
            }
            if comments.isEmpty {
                root.replaceSpreadsheetChild("legacyDrawing", with: nil, after: beforeLegacyDrawing)
            } else {
                while package.parts["/xl/comments\(nextCommentsID).xml"] != nil { nextCommentsID += 1 }
                let cID = nextCommentsID
                nextCommentsID += 1
                let commentsPart = "/xl/comments\(cID).xml"
                let vmlPart = "/xl/drawings/vmlDrawing\(cID).vml"
                try package.setXMLPart(
                    commentsPart,
                    contentType: SpreadsheetXML.content + "comments+xml",
                    document: buildCommentsXML()
                )
                _ = package.addRelationship(
                    from: part,
                    type: OPCNamespaces.relationships + "/comments",
                    target: OPCPackage.relativeTarget(to: commentsPart, from: part)
                )
                let vmlData = Data(buildCommentsVML().utf8)
                package.setBinaryPart(
                    vmlPart,
                    defaultExtensionType: ("vml", "application/vnd.openxmlformats-officedocument.vmlDrawing"),
                    data: vmlData
                )
                let vmlRid = package.addRelationship(
                    from: part,
                    type: OPCNamespaces.relationships + "/vmlDrawing",
                    target: OPCPackage.relativeTarget(to: vmlPart, from: part)
                )
                root.replaceSpreadsheetChild(
                    "legacyDrawing",
                    with: SwiftOfficeCore.XMLElement("legacyDrawing", [("r:id", vmlRid)]),
                    after: beforeLegacyDrawing
                )
            }
        }

        // 10. tables (tableParts)
        let beforeTableParts = beforeLegacyDrawing + [
            "legacyDrawing", "legacyDrawingHF", "drawingHF", "picture",
            "oleObjects", "controls", "webPublishItems"
        ]
        if original?.tables != tables {
            let normPart = OPCPackage.normalizePartPath(part)
            package.relationshipsByPart[normPart]?.removeAll { $0.type.hasSuffix("/table") }
            if tables.isEmpty {
                root.replaceSpreadsheetChild("tableParts", with: nil, after: beforeTableParts)
            } else {
                var tpElements: [SwiftOfficeCore.XMLElement] = []
                for table in tables {
                    while package.parts["/xl/tables/table\(nextTableID).xml"] != nil { nextTableID += 1 }
                    let tID = nextTableID
                    nextTableID += 1
                    let tablePart = "/xl/tables/table\(tID).xml"
                    let normRange = table.range.normalized
                    let colCount = normRange.columnCount
                    var colElements: [SwiftOfficeCore.XMLElement] = []
                    for cIdx in 0..<colCount {
                        let colName: String
                        if cIdx < table.columnNames.count, !table.columnNames[cIdx].isEmpty {
                            colName = table.columnNames[cIdx]
                        } else {
                            colName = "Column\(cIdx + 1)"
                        }
                        colElements.append(
                            SwiftOfficeCore.XMLElement("tableColumn", [("id", String(cIdx + 1)), ("name", colName)])
                        )
                    }
                    var tableAttrs: [(String, String)] = [
                        ("xmlns", SpreadsheetXML.namespace),
                        ("id", String(tID)),
                        ("name", table.name),
                        ("displayName", table.name),
                        ("ref", normRange.description),
                        ("headerRowCount", table.hasHeaderRow ? "1" : "0"),
                        ("totalsRowCount", table.hasTotalsRow ? "1" : "0")
                    ]
                    if !table.hasTotalsRow {
                        tableAttrs.append(("totalsRowShown", "0"))
                    }
                    var tableChildren: [SwiftOfficeCore.XMLElement] = []
                    if table.hasHeaderRow {
                        let filterEndRow = table.hasTotalsRow ? max(normRange.start.row, normRange.end.row - 1) : normRange.end.row
                        let filterRange = CellRange(
                            uncheckedStart: normRange.start,
                            end: CellAddress(uncheckedRow: filterEndRow, column: normRange.end.column)
                        )
                        tableChildren.append(SwiftOfficeCore.XMLElement("autoFilter", [("ref", filterRange.description)]))
                    }
                    tableChildren.append(
                        SwiftOfficeCore.XMLElement("tableColumns", [("count", String(colElements.count))], elements: colElements)
                    )
                    tableChildren.append(SwiftOfficeCore.XMLElement("tableStyleInfo", [
                        ("name", "TableStyleMedium2"),
                        ("showFirstColumn", "0"),
                        ("showLastColumn", "0"),
                        ("showRowStripes", "1"),
                        ("showColumnStripes", "0")
                    ]))
                    let tableDoc = SwiftOfficeCore.XMLDocument(root: SwiftOfficeCore.XMLElement("table", tableAttrs, elements: tableChildren))
                    try package.setXMLPart(
                        tablePart,
                        contentType: SpreadsheetXML.content + "table+xml",
                        document: tableDoc
                    )
                    let tRid = package.addRelationship(
                        from: part,
                        type: OPCNamespaces.relationships + "/table",
                        target: OPCPackage.relativeTarget(to: tablePart, from: part)
                    )
                    tpElements.append(SwiftOfficeCore.XMLElement("tablePart", [("r:id", tRid)]))
                }
                root.replaceSpreadsheetChild(
                    "tableParts",
                    with: SwiftOfficeCore.XMLElement("tableParts", [("count", String(tpElements.count))], elements: tpElements),
                    after: beforeTableParts
                )
            }
        }

        return root
    }

    private func buildCommentsXML() -> SwiftOfficeCore.XMLDocument {
        var authorList: [String] = []
        var authorMap: [String: Int] = [:]
        let sortedAddrs = comments.keys.sorted()
        for addr in sortedAddrs {
            let author = comments[addr]?.author ?? ""
            if authorMap[author] == nil {
                authorMap[author] = authorList.count
                authorList.append(author)
            }
        }
        if authorList.isEmpty { authorList = [""] }
        let authorsNode = SwiftOfficeCore.XMLElement(
            "authors",
            elements: authorList.map { SwiftOfficeCore.XMLElement("author", text: $0) }
        )
        let commentNodes: [SwiftOfficeCore.XMLElement] = sortedAddrs.compactMap { addr in
            guard let item = comments[addr] else { return nil }
            let aid = authorMap[item.author] ?? 0
            let escaped = SpreadsheetXML.escape(item.text)
            let textNode = SwiftOfficeCore.XMLElement("text", elements: [
                SwiftOfficeCore.XMLElement("t", [("xml:space", "preserve")], text: escaped)
            ])
            return SwiftOfficeCore.XMLElement(
                "comment",
                [("ref", addr.description), ("authorId", String(aid))],
                elements: [textNode]
            )
        }
        let root = SwiftOfficeCore.XMLElement(
            "comments",
            [("xmlns", SpreadsheetXML.namespace)],
            elements: [authorsNode, SwiftOfficeCore.XMLElement("commentList", elements: commentNodes)]
        )
        return SwiftOfficeCore.XMLDocument(root: root)
    }

    private func buildCommentsVML() -> String {
        var shapes = ""
        for (idx, addr) in comments.keys.sorted().enumerated() {
            let shapeID = 1025 + idx
            let row0 = max(0, addr.row - 1)
            let col0 = max(0, addr.column - 1)
            shapes += """
            <v:shape id="_x0000_s\(shapeID)" type="#_x0000_t202" \
            style="position:absolute;margin-left:59.25pt;margin-top:1.5pt;width:108pt;height:59.25pt;z-index:\(idx + 1);visibility:hidden" \
            fillcolor="#ffffe1" o:insetmode="auto">\
            <v:fill color2="#ffffe1"/><v:shadow on="t" color="black" obscured="t"/>\
            <v:path o:connecttype="none"/><v:textbox style="mso-direction-alt:auto"><div style="text-align:left"/></v:textbox>\
            <x:ClientData ObjectType="Note"><x:MoveWithCells/><x:SizeWithCells/>\
            <x:Anchor>\(col0 + 1), 15, \(row0), 2, \(col0 + 3), 15, \(row0 + 4), 4</x:Anchor>\
            <x:AutoFill>False</x:AutoFill><x:Row>\(row0)</x:Row><x:Column>\(col0)</x:Column></x:ClientData></v:shape>
            """
        }
        return """
        <xml xmlns:v="urn:schemas-microsoft-com:vml" \
        xmlns:o="urn:schemas-microsoft-com:office:office" \
        xmlns:x="urn:schemas-microsoft-com:office:excel">\
        <o:shapelayout v:ext="edit"><o:idmap v:ext="edit" data="1"/></o:shapelayout>\
        <v:shapetype id="_x0000_t202" coordsize="21600,21600" o:spt="202" path="m,l,21600r21600,l21600,xe">\
        <v:stroke joinstyle="miter"/><v:path gradientshapeok="t" o:connecttype="rect"/></v:shapetype>\
        \(shapes)</xml>
        """
    }

    private func writeDrawingPart(
        drawingPart: String,
        package: inout OPCPackage,
        limits: SecurityLimits,
        nextMediaID: inout Int,
        nextChartID: inout Int
    ) throws -> SwiftOfficeCore.XMLDocument {
        var anchorNodes: [SwiftOfficeCore.XMLElement] = []
        for (idx, item) in drawings.enumerated() {
            let objectID = String(idx + 2)
            let fromMarker = SwiftOfficeCore.XMLElement("xdr:from", elements: [
                SwiftOfficeCore.XMLElement("xdr:col", text: String(max(0, item.from.column - 1))),
                SwiftOfficeCore.XMLElement("xdr:colOff", text: String(item.fromOffset.x.emu)),
                SwiftOfficeCore.XMLElement("xdr:row", text: String(max(0, item.from.row - 1))),
                SwiftOfficeCore.XMLElement("xdr:rowOff", text: String(item.fromOffset.y.emu))
            ])
            let objectElement: SwiftOfficeCore.XMLElement
            switch item.content {
            case .picture(let asset):
                let meta = try? asset.inspectMetadata(limits: limits)
                let fmt = asset.formatHint ?? meta?.format ?? .png
                let ext = fmt == .unknown ? "png" : fmt.fileExtension
                let mime = fmt == .unknown ? "image/png" : fmt.mimeType
                while package.parts["/xl/media/image\(nextMediaID).\(ext)"] != nil { nextMediaID += 1 }
                let mediaPath = "/xl/media/image\(nextMediaID).\(ext)"
                nextMediaID += 1
                package.setBinaryPart(mediaPath, defaultExtensionType: (ext, mime), data: asset.data)
                let imgRid = package.addRelationship(
                    from: drawingPart,
                    type: OPCRelationshipTypes.image,
                    target: OPCPackage.relativeTarget(to: mediaPath, from: drawingPart)
                )
                var blipChildren: [SwiftOfficeCore.XMLElement] = [
                    SwiftOfficeCore.XMLElement("a:blip", [("r:embed", imgRid)])
                ]
                if !item.crop.isZero {
                    blipChildren.append(SwiftOfficeCore.XMLElement("a:srcRect", [
                        ("l", String(Int((item.crop.leadingPercent * 1000).rounded()))),
                        ("t", String(Int((item.crop.topPercent * 1000).rounded()))),
                        ("r", String(Int((item.crop.trailingPercent * 1000).rounded()))),
                        ("b", String(Int((item.crop.bottomPercent * 1000).rounded())))
                    ]))
                }
                blipChildren.append(SwiftOfficeCore.XMLElement("a:stretch", elements: [SwiftOfficeCore.XMLElement("a:fillRect")]))
                var cNvAttrs: [(String, String)] = [
                    ("id", objectID),
                    ("name", item.name ?? "Picture \(idx + 1)")
                ]
                if let alt = item.altText, !alt.isEmpty { cNvAttrs.append(("descr", alt)) }
                objectElement = SwiftOfficeCore.XMLElement("xdr:pic", elements: [
                    SwiftOfficeCore.XMLElement("xdr:nvPicPr", elements: [
                        SwiftOfficeCore.XMLElement("xdr:cNvPr", cNvAttrs),
                        SwiftOfficeCore.XMLElement("xdr:cNvPicPr", elements: [
                            SwiftOfficeCore.XMLElement("a:picLocks", [("noChangeAspect", "1")])
                        ])
                    ]),
                    SwiftOfficeCore.XMLElement("xdr:blipFill", elements: blipChildren),
                    SwiftOfficeCore.XMLElement("xdr:spPr", elements: [
                        SwiftOfficeCore.XMLElement("a:prstGeom", [("prst", "rect")], elements: [SwiftOfficeCore.XMLElement("a:avLst")])
                    ])
                ])

            case .chart(let chartModel):
                while package.parts["/xl/charts/chart\(nextChartID).xml"] != nil { nextChartID += 1 }
                let chartPath = "/xl/charts/chart\(nextChartID).xml"
                nextChartID += 1
                let chartDoc: SwiftOfficeCore.XMLDocument
                if let preservedXML = item.chartXML, !item.isAuthored {
                    chartDoc = SwiftOfficeCore.XMLDocument(root: preservedXML)
                } else {
                    chartDoc = DrawingMLChartWriter.buildChartDocument(for: chartModel, workbookRelId: nil)
                }
                try package.setXMLPart(chartPath, contentType: OPCContentTypes.chart, document: chartDoc)
                let chartRid = package.addRelationship(
                    from: drawingPart,
                    type: OPCRelationshipTypes.chart,
                    target: OPCPackage.relativeTarget(to: chartPath, from: drawingPart)
                )
                var cNvAttrs: [(String, String)] = [
                    ("id", objectID),
                    ("name", item.name ?? "Chart \(idx + 1)")
                ]
                if let alt = item.altText, !alt.isEmpty { cNvAttrs.append(("descr", alt)) }
                objectElement = SwiftOfficeCore.XMLElement("xdr:graphicFrame", [("macro", "")], elements: [
                    SwiftOfficeCore.XMLElement("xdr:nvGraphicFramePr", elements: [
                        SwiftOfficeCore.XMLElement("xdr:cNvPr", cNvAttrs),
                        SwiftOfficeCore.XMLElement("xdr:cNvGraphicFramePr")
                    ]),
                    SwiftOfficeCore.XMLElement("xdr:xfrm", elements: [
                        SwiftOfficeCore.XMLElement("a:off", [("x", "0"), ("y", "0")]),
                        SwiftOfficeCore.XMLElement("a:ext", [("cx", "0"), ("cy", "0")])
                    ]),
                    SwiftOfficeCore.XMLElement("a:graphic", elements: [
                        SwiftOfficeCore.XMLElement("a:graphicData", [("uri", OPCNamespaces.chartML)], elements: [
                            SwiftOfficeCore.XMLElement("c:chart", [
                                ("xmlns:c", OPCNamespaces.chartML),
                                ("xmlns:r", OPCNamespaces.relationships),
                                ("r:id", chartRid)
                            ])
                        ])
                    ])
                ])
            }

            if let to = item.to {
                let toMarker = SwiftOfficeCore.XMLElement("xdr:to", elements: [
                    SwiftOfficeCore.XMLElement("xdr:col", text: String(max(0, to.column - 1))),
                    SwiftOfficeCore.XMLElement("xdr:colOff", text: String(item.toOffset.x.emu)),
                    SwiftOfficeCore.XMLElement("xdr:row", text: String(max(0, to.row - 1))),
                    SwiftOfficeCore.XMLElement("xdr:rowOff", text: String(item.toOffset.y.emu))
                ])
                anchorNodes.append(SwiftOfficeCore.XMLElement("xdr:twoCellAnchor", elements: [
                    fromMarker, toMarker, objectElement, SwiftOfficeCore.XMLElement("xdr:clientData")
                ]))
            } else {
                let sz = item.size ?? SlideSize(width: .pt(240), height: .pt(160))
                let extNode = SwiftOfficeCore.XMLElement("xdr:ext", [
                    ("cx", String(max(1, sz.width.emu))),
                    ("cy", String(max(1, sz.height.emu)))
                ])
                anchorNodes.append(SwiftOfficeCore.XMLElement("xdr:oneCellAnchor", elements: [
                    fromMarker, extNode, objectElement, SwiftOfficeCore.XMLElement("xdr:clientData")
                ]))
            }
        }
        let wsDr = SwiftOfficeCore.XMLElement(
            "xdr:wsDr",
            [
                ("xmlns:xdr", SpreadsheetXML.drawingNamespace),
                ("xmlns:a", OPCNamespaces.drawingML),
                ("xmlns:r", OPCNamespaces.relationships)
            ],
            elements: anchorNodes
        )
        return SwiftOfficeCore.XMLDocument(root: wsDr)
    }
}

private extension Cell {
    func xml(
        _ address: CellAddress,
        styles: inout SpreadsheetStyles,
        epoch1904: Bool,
        previousStyle: String?
    ) throws -> SwiftOfficeCore.XMLElement {
        var result = SwiftOfficeCore.XMLElement("c", [("r", address.description)])
        let needsDateStyle: Bool
        if case .date = value {
            needsDateStyle = !SpreadsheetFormat.isDate(style.numberFormat)
        } else {
            needsDateStyle = false
        }
        let id = try (needsDateStyle ? nil : previousStyle) ?? String(styles.id(for: self))
        if id != "0" { result[attribute: "s"] = id }
        if let formula {
            let expression = formula.hasPrefix("=") ? String(formula.dropFirst()) : formula
            guard !expression.isEmpty, expression.utf16.count <= 8192 else {
                throw SpreadsheetError.invalidCell("Invalid formula at \(address)")
            }
            result.append(SwiftOfficeCore.XMLElement("f", text: expression))
        }
        switch value {
        case .blank: break
        case .text(let text):
            guard text.utf16.count <= 32_767 else { throw SpreadsheetError.invalidCell("Text too long at \(address)") }
            let escaped = SpreadsheetXML.escape(text)
            if formula == nil {
                result[attribute: "t"] = "inlineStr"
                result.append(SwiftOfficeCore.XMLElement("is", elements: [
                    SwiftOfficeCore.XMLElement("t", [("xml:space", "preserve")], text: escaped)
                ]))
            } else {
                result[attribute: "t"] = "str"
                result.append(SwiftOfficeCore.XMLElement("v", text: escaped))
            }
        case .number(let number):
            guard number.isFinite else { throw SpreadsheetError.invalidCell(address.description) }
            result.append(SwiftOfficeCore.XMLElement("v", text: SpreadsheetFormat.general(number)))
        case .boolean(let flag):
            result[attribute: "t"] = "b"
            result.append(SwiftOfficeCore.XMLElement("v", text: flag ? "1" : "0"))
        case .date(let date):
            let serial = SpreadsheetFormat.serial(date, epoch1904: epoch1904)
            guard serial.isFinite else { throw SpreadsheetError.invalidCell(address.description) }
            result.append(SwiftOfficeCore.XMLElement("v", text: String(serial)))
        case .error(let message):
            result[attribute: "t"] = "e"
            result.append(SwiftOfficeCore.XMLElement("v", text: message))
        }
        return result
    }
}
