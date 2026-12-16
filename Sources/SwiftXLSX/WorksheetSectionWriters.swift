import Foundation
import SwiftOfficeCore
import SwiftOfficeRender

extension Worksheet {
    func writeSheetTabColor(
        root: inout SwiftOfficeCore.XMLElement,
        original: Worksheet?
    ) throws {
        guard original?.tabColor != tabColor else { return }
        let wsOrder = SpreadsheetSchemaOrder.worksheet
        if let tabColor {
            var sheetPr = root.firstChild(localName: "sheetPr") ?? SwiftOfficeCore.XMLElement("sheetPr")
            let argb = try SpreadsheetStyles.argb(tabColor)
            sheetPr.replaceOrderedChild(
                "tabColor",
                with: SwiftOfficeCore.XMLElement("tabColor", [("rgb", argb)]),
                order: SpreadsheetSchemaOrder.sheetPr
            )
            root.replaceOrderedChild("sheetPr", with: sheetPr, order: wsOrder)
        } else if var sheetPr = root.firstChild(localName: "sheetPr") {
            sheetPr.replaceOrderedChild("tabColor", with: nil, order: SpreadsheetSchemaOrder.sheetPr)
            root.replaceOrderedChild("sheetPr", with: sheetPr.children.isEmpty ? nil : sheetPr, order: wsOrder)
        }
    }

    func writeSheetFreezePane(
        root: inout SwiftOfficeCore.XMLElement,
        original: Worksheet?
    ) {
        guard original?.freezePane != freezePane else { return }
        let wsOrder = SpreadsheetSchemaOrder.worksheet
        let svOrder = SpreadsheetSchemaOrder.sheetView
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

            var views = root.firstChild(localName: "sheetViews") ?? SwiftOfficeCore.XMLElement("sheetViews")
            var view = views.firstChild(localName: "sheetView")
                ?? SwiftOfficeCore.XMLElement("sheetView", [("workbookViewId", "0")])
            if view[attribute: "workbookViewId"] == nil { view[attribute: "workbookViewId"] = "0" }
            view.replaceOrderedChild("pane", with: SwiftOfficeCore.XMLElement("pane", paneAttrs), order: svOrder)
            view.replaceAllOrderedChildren(
                "selection",
                with: [SwiftOfficeCore.XMLElement("selection", [
                    ("pane", activePane),
                    ("activeCell", topLeft.description),
                    ("sqref", topLeft.description)
                ])],
                order: svOrder
            )
            views.replaceOrderedChild("sheetView", with: view, order: ["sheetView": 10])
            root.replaceOrderedChild("sheetViews", with: views, order: wsOrder)
        } else if var views = root.firstChild(localName: "sheetViews"),
                  var view = views.firstChild(localName: "sheetView") {
            view.replaceOrderedChild("pane", with: nil, order: svOrder)
            view.replaceAllOrderedChildren(
                "selection",
                with: [SwiftOfficeCore.XMLElement("selection", [("activeCell", "A1"), ("sqref", "A1")])],
                order: svOrder
            )
            views.replaceOrderedChild("sheetView", with: view, order: ["sheetView": 10])
            root.replaceOrderedChild("sheetViews", with: views, order: wsOrder)
        }
    }

    func writeColsElement(
        root: inout SwiftOfficeCore.XMLElement,
        original: Worksheet?
    ) throws {
        guard original?.columnWidths != columnWidths || original?.hiddenColumns != hiddenColumns else {
            return
        }
        let wsOrder = SpreadsheetSchemaOrder.worksheet
        var existingColAttrs: [Int: [(String, String)]] = [:]
        for oldCol in root.firstChild(localName: "cols")?.children(localName: "col") ?? [] {
            if let cMin = oldCol[attribute: "min"].flatMap(Int.init),
               let cMax = oldCol[attribute: "max"].flatMap(Int.init),
               cMin >= 1, cMax >= cMin, cMax <= CellAddress.maxColumn {
                let preserved = oldCol.attributes.compactMap { attr -> (String, String)? in
                    if ["min", "max", "width", "customWidth", "hidden"].contains(attr.name) { return nil }
                    return (attr.name, attr.value)
                }
                if !preserved.isEmpty {
                    for c in cMin...cMax { existingColAttrs[c] = preserved }
                }
            }
        }
        var colIndices = Set(columnWidths.keys)
        colIndices.formUnion(hiddenColumns)
        colIndices.formUnion(existingColAttrs.keys)
        var columns = [SwiftOfficeCore.XMLElement]()
        for index in colIndices.sorted() {
            guard (1...CellAddress.maxColumn).contains(index) else {
                throw SpreadsheetError.invalidAddress(String(index))
            }
            var attrs: [(String, String)] = [("min", String(index)), ("max", String(index))]
            if let width = columnWidths[index] {
                guard (0...255).contains(width) else {
                    throw SpreadsheetError.invalidCell("Invalid column width")
                }
                attrs.append(("width", String(width)))
                attrs.append(("customWidth", "1"))
            }
            if hiddenColumns.contains(index) { attrs.append(("hidden", "1")) }
            if let extra = existingColAttrs[index] { attrs.append(contentsOf: extra) }
            columns.append(SwiftOfficeCore.XMLElement("col", attrs))
        }
        root.replaceOrderedChild(
            "cols",
            with: columns.isEmpty ? nil : SwiftOfficeCore.XMLElement("cols", elements: columns),
            order: wsOrder
        )
    }

    func writeFilterMergesFormattingAndValidations(
        root: inout SwiftOfficeCore.XMLElement,
        original: Worksheet?,
        styles: inout SpreadsheetStyles
    ) throws {
        let wsOrder = SpreadsheetSchemaOrder.worksheet
        if original?.autoFilterRange != autoFilterRange {
            let afNode = autoFilterRange.map {
                SwiftOfficeCore.XMLElement("autoFilter", [("ref", $0.description)])
            }
            root.replaceOrderedChild("autoFilter", with: afNode, order: wsOrder)
        }
        if original?.mergedRanges != mergedRanges {
            let mergeNodes = mergedRanges.map {
                SwiftOfficeCore.XMLElement("mergeCell", [("ref", $0.description)])
            }
            let merges = SwiftOfficeCore.XMLElement(
                "mergeCells",
                [("count", String(mergeNodes.count))],
                elements: mergeNodes
            )
            root.replaceOrderedChild("mergeCells", with: mergeNodes.isEmpty ? nil : merges, order: wsOrder)
        }
        if original?.conditionalFormats != conditionalFormats {
            let cfElements = try buildConditionalFormattingElements(styles: &styles)
            root.replaceAllOrderedChildren("conditionalFormatting", with: cfElements, order: wsOrder)
        }
        if original?.dataValidations != dataValidations {
            let dvNode = buildDataValidationsElement()
            root.replaceOrderedChild("dataValidations", with: dvNode, order: wsOrder)
        }
    }

    func writeHyperlinksSection(
        part: String,
        normPart: String,
        root: inout SwiftOfficeCore.XMLElement,
        original: Worksheet?,
        effectiveCells: [CellAddress: Cell],
        package: inout OPCPackage
    ) {
        guard Self.didHyperlinksChange(original: original, effectiveCells: effectiveCells) else {
            return
        }
        let wsOrder = SpreadsheetSchemaOrder.worksheet
        package.relationshipsByPart[normPart]?.removeAll { $0.type.hasSuffix("/hyperlink") }
        var linkAddrs: [CellAddress] = []
        for (addr, cell) in effectiveCells where !(cell.hyperlink ?? "").isEmpty {
            linkAddrs.append(addr)
        }
        linkAddrs.sort()
        var linkNodes = [SwiftOfficeCore.XMLElement]()
        for addr in linkAddrs {
            guard let target = effectiveCells[addr]?.hyperlink, !target.isEmpty else { continue }
            if target.contains("://") || target.lowercased().hasPrefix("mailto:") {
                let baseURL: String
                let fragment: String?
                if let hashIdx = target.firstIndex(of: "#") {
                    baseURL = String(target[..<hashIdx])
                    let frag = String(target[target.index(after: hashIdx)...])
                    fragment = frag.isEmpty ? nil : frag
                } else {
                    baseURL = target
                    fragment = nil
                }
                let rid = package.addRelationship(
                    from: part,
                    type: OPCRelationshipTypes.hyperlink,
                    target: baseURL,
                    isExternal: true
                )
                var attrs: [(String, String)] = [("ref", addr.description), ("r:id", rid)]
                if let fragment { attrs.append(("location", fragment)) }
                linkNodes.append(SwiftOfficeCore.XMLElement("hyperlink", attrs))
            } else {
                linkNodes.append(
                    SwiftOfficeCore.XMLElement("hyperlink", [("ref", addr.description), ("location", target)])
                )
            }
        }
        root.replaceOrderedChild(
            "hyperlinks",
            with: linkNodes.isEmpty ? nil : SwiftOfficeCore.XMLElement("hyperlinks", elements: linkNodes),
            order: wsOrder
        )
    }

    private static func didHyperlinksChange(
        original: Worksheet?,
        effectiveCells: [CellAddress: Cell]
    ) -> Bool {
        guard let orig = original else {
            return effectiveCells.values.contains { $0.hyperlink != nil }
        }
        if orig.cells.count != effectiveCells.count {
            return orig.cells.compactMapValues(\.hyperlink) != effectiveCells.compactMapValues(\.hyperlink)
        }
        for (addr, cell) in effectiveCells where orig.cells[addr]?.hyperlink != cell.hyperlink {
            return true
        }
        for (addr, cell) in orig.cells where effectiveCells[addr]?.hyperlink != cell.hyperlink {
            return true
        }
        return false
    }

    func writePageMarginsAndSetup(
        root: inout SwiftOfficeCore.XMLElement,
        original: Worksheet?
    ) {
        guard original?.pageSetup != pageSetup else { return }
        let wsOrder = SpreadsheetSchemaOrder.worksheet
        guard let ps = pageSetup else {
            root.replaceOrderedChild("pageMargins", with: nil, order: wsOrder)
            root.replaceOrderedChild("pageSetup", with: nil, order: wsOrder)
            return
        }
        if let m = ps.margins {
            let marginsEl = SwiftOfficeCore.XMLElement("pageMargins", [
                ("left", String(m.left)),
                ("right", String(m.right)),
                ("top", String(m.top)),
                ("bottom", String(m.bottom)),
                ("header", String(m.header)),
                ("footer", String(m.footer))
            ])
            root.replaceOrderedChild("pageMargins", with: marginsEl, order: wsOrder)
        }
        var setupAttrs: [(String, String)] = []
        if let paper = ps.paperSize { setupAttrs.append(("paperSize", String(paper))) }
        if let scale = ps.scale { setupAttrs.append(("scale", String(scale))) }
        if let fitW = ps.fitToWidth { setupAttrs.append(("fitToWidth", String(fitW))) }
        if let fitH = ps.fitToHeight { setupAttrs.append(("fitToHeight", String(fitH))) }
        if ps.orientation != .default { setupAttrs.append(("orientation", ps.orientation.rawValue)) }
        if !setupAttrs.isEmpty {
            var sheetPr = root.firstChild(localName: "sheetPr") ?? SwiftOfficeCore.XMLElement("sheetPr")
            if ps.fitToWidth != nil || ps.fitToHeight != nil {
                sheetPr.replaceOrderedChild(
                    "pageSetUpPr",
                    with: SwiftOfficeCore.XMLElement("pageSetUpPr", [("fitToPage", "1")]),
                    order: SpreadsheetSchemaOrder.sheetPr
                )
                root.replaceOrderedChild("sheetPr", with: sheetPr, order: wsOrder)
            }
            root.replaceOrderedChild(
                "pageSetup",
                with: SwiftOfficeCore.XMLElement("pageSetup", setupAttrs),
                order: wsOrder
            )
        }
    }

    func writeDrawingSection(
        part: String,
        normPart: String,
        root: inout SwiftOfficeCore.XMLElement,
        original: Worksheet?,
        limits: SecurityLimits,
        package: inout OPCPackage,
        nextMediaID: inout Int,
        nextChartID: inout Int,
        nextDrawingID: inout Int
    ) throws {
        let drawingsModified = drawings.contains(where: \.isAuthored)
            || (original.map { $0.drawings != drawings } ?? !drawings.isEmpty)
        guard drawingsModified else { return }

        let wsOrder = SpreadsheetSchemaOrder.worksheet
        let oldDrawingParts = (package.relationshipsByPart[normPart] ?? [])
            .filter { !$0.isExternal && $0.type.hasSuffix("/drawing") }
            .map { OPCPackage.resolveTarget($0.target, relativeTo: part) }
        package.relationshipsByPart[normPart]?.removeAll { $0.type.hasSuffix("/drawing") }
        for oldDP in oldDrawingParts {
            Workbook.purgePart(oldDP, from: &package)
        }
        guard !drawings.isEmpty || !preservedDrawingAnchors.isEmpty else {
            root.replaceOrderedChild("drawing", with: nil, order: wsOrder)
            return
        }
        while package.hasPart("/xl/drawings/drawing\(nextDrawingID).xml") { nextDrawingID += 1 }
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
        root.replaceOrderedChild(
            "drawing",
            with: SwiftOfficeCore.XMLElement("drawing", [("r:id", rid)]),
            order: wsOrder
        )
    }

    func writeCommentsAndVMLSection(
        part: String,
        normPart: String,
        root: inout SwiftOfficeCore.XMLElement,
        original: Worksheet?,
        package: inout OPCPackage,
        nextCommentsID: inout Int
    ) throws {
        guard original?.comments != comments else { return }
        let wsOrder = SpreadsheetSchemaOrder.worksheet
        let oldCommentParts = (package.relationshipsByPart[normPart] ?? [])
            .filter {
                !$0.isExternal && ($0.type.hasSuffix("/comments") || $0.type.hasSuffix("/vmlDrawing"))
            }
            .map { OPCPackage.resolveTarget($0.target, relativeTo: part) }
        package.relationshipsByPart[normPart]?.removeAll {
            $0.type.hasSuffix("/comments") || $0.type.hasSuffix("/vmlDrawing")
        }
        for oldCP in oldCommentParts {
            Workbook.purgePart(oldCP, from: &package)
        }
        guard !comments.isEmpty || !preservedNonNoteVMLFragments.isEmpty else {
            root.replaceOrderedChild("legacyDrawing", with: nil, order: wsOrder)
            return
        }
        while package.hasPart("/xl/comments\(nextCommentsID).xml")
            || package.hasPart("/xl/drawings/vmlDrawing\(nextCommentsID).vml") {
            nextCommentsID += 1
        }
        let cID = nextCommentsID
        nextCommentsID += 1
        if !comments.isEmpty {
            let commentsPart = "/xl/comments\(cID).xml"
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
        }
        let vmlPart = "/xl/drawings/vmlDrawing\(cID).vml"
        let vmlMime = "application/vnd.openxmlformats-officedocument.vmlDrawing"
        package.setBinaryPart(
            vmlPart,
            defaultExtensionType: ("vml", vmlMime),
            data: Data(buildCommentsVML().utf8)
        )
        for vRel in preservedVMLRelationships {
            let relTarget = vRel.isExternal
                ? vRel.resolvedTarget
                : OPCPackage.relativeTarget(to: vRel.resolvedTarget, from: vmlPart)
            _ = package.addRelationship(
                from: vmlPart,
                type: vRel.type,
                target: relTarget,
                isExternal: vRel.isExternal,
                preferredId: vRel.oldId
            )
        }
        let vmlRid = package.addRelationship(
            from: part,
            type: OPCNamespaces.relationships + "/vmlDrawing",
            target: OPCPackage.relativeTarget(to: vmlPart, from: part)
        )
        root.replaceOrderedChild(
            "legacyDrawing",
            with: SwiftOfficeCore.XMLElement("legacyDrawing", [("r:id", vmlRid)]),
            order: wsOrder
        )
    }

    func writeTablesSection(
        part: String,
        normPart: String,
        root: inout SwiftOfficeCore.XMLElement,
        original: Worksheet?,
        resolvedTableColumnNames: [[String]],
        package: inout OPCPackage,
        nextTableFileID: inout Int,
        usedTableNumericIDs: inout Set<Int>,
        usedTableNamesLower: inout Set<String>
    ) throws {
        guard original?.tables != tables else { return }
        let wsOrder = SpreadsheetSchemaOrder.worksheet
        let oldTableParts = (package.relationshipsByPart[normPart] ?? [])
            .filter { !$0.isExternal && $0.type.hasSuffix("/table") }
            .map { OPCPackage.resolveTarget($0.target, relativeTo: part) }
        package.relationshipsByPart[normPart]?.removeAll { $0.type.hasSuffix("/table") }
        for oldTP in oldTableParts {
            Workbook.purgePart(oldTP, from: &package)
        }
        guard !tables.isEmpty else {
            root.replaceOrderedChild("tableParts", with: nil, order: wsOrder)
            return
        }
        var tpElements: [SwiftOfficeCore.XMLElement] = []
        for (tIdx, table) in tables.enumerated() {
            while package.hasPart("/xl/tables/table\(nextTableFileID).xml") { nextTableFileID += 1 }
            let fileID = nextTableFileID
            nextTableFileID += 1

            var uniqueAttrID = fileID
            while usedTableNumericIDs.contains(uniqueAttrID) { uniqueAttrID += 1 }
            usedTableNumericIDs.insert(uniqueAttrID)

            let baseCleanName = Workbook.sanitizeTableIdentifier(table.name, fallbackIndex: uniqueAttrID)
            var finalTableName = baseCleanName
            var nameSuffix = 2
            while !usedTableNamesLower.insert(finalTableName.lowercased()).inserted {
                finalTableName = "\(baseCleanName)_\(nameSuffix)"
                nameSuffix += 1
            }

            let tablePart = "/xl/tables/table\(fileID).xml"
            let colNames = tIdx < resolvedTableColumnNames.count ? resolvedTableColumnNames[tIdx] : []
            let tableDoc = Self.buildTablePartDocument(
                table: table,
                uniqueAttrID: uniqueAttrID,
                finalTableName: finalTableName,
                colNames: colNames
            )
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
        root.replaceOrderedChild(
            "tableParts",
            with: SwiftOfficeCore.XMLElement(
                "tableParts",
                [("count", String(tpElements.count))],
                elements: tpElements
            ),
            order: wsOrder
        )
    }

    private static func buildTablePartDocument(
        table: SpreadsheetTable,
        uniqueAttrID: Int,
        finalTableName: String,
        colNames: [String]
    ) -> SwiftOfficeCore.XMLDocument {
        let normRange = table.range.normalized
        let existingCols = table.sourceTableElement?
            .firstChild(localName: "tableColumns")?
            .children(localName: "tableColumn") ?? []
        let colElements: [SwiftOfficeCore.XMLElement] = (0..<normRange.columnCount).map { cIdx in
            let colName = cIdx < colNames.count ? colNames[cIdx] : "Column\(cIdx + 1)"
            if var baseCol = existingCols.indices.contains(cIdx)
                ? existingCols[cIdx]
                : existingCols.first(where: { $0[attribute: "name"]?.caseInsensitiveCompare(colName) == .orderedSame }) {
                baseCol[attribute: "id"] = String(cIdx + 1)
                baseCol[attribute: "name"] = colName
                return baseCol
            }
            return SwiftOfficeCore.XMLElement("tableColumn", [("id", String(cIdx + 1)), ("name", colName)])
        }

        let autoFilterEl: SwiftOfficeCore.XMLElement?
        if table.hasHeaderRow {
            let filterEndRow = table.hasTotalsRow
                ? max(normRange.start.row, normRange.end.row - 1)
                : normRange.end.row
            let filterRange = CellRange(
                uncheckedStart: normRange.start,
                end: CellAddress(uncheckedRow: filterEndRow, column: normRange.end.column)
            )
            var af = table.sourceTableElement?.firstChild(localName: "autoFilter")
                ?? SwiftOfficeCore.XMLElement("autoFilter")
            af[attribute: "ref"] = filterRange.description
            autoFilterEl = af
        } else {
            autoFilterEl = nil
        }

        let colsEl = SwiftOfficeCore.XMLElement(
            "tableColumns", [("count", String(colElements.count))], elements: colElements
        )
        let tableOrder = ["autoFilter": 10, "sortState": 20, "tableColumns": 30, "tableStyleInfo": 40, "extLst": 50]
        if var preserved = table.sourceTableElement {
            if preserved[attribute: "xmlns"] == nil { preserved[attribute: "xmlns"] = SpreadsheetXML.namespace }
            preserved[attribute: "id"] = String(uniqueAttrID)
            preserved[attribute: "name"] = finalTableName
            preserved[attribute: "displayName"] = finalTableName
            preserved[attribute: "ref"] = normRange.description
            preserved[attribute: "headerRowCount"] = table.hasHeaderRow ? "1" : "0"
            preserved[attribute: "totalsRowCount"] = table.hasTotalsRow ? "1" : "0"
            if !table.hasTotalsRow { preserved[attribute: "totalsRowShown"] = "0" }
            preserved.replaceOrderedChild("autoFilter", with: autoFilterEl, order: tableOrder)
            preserved.replaceOrderedChild("tableColumns", with: colsEl, order: tableOrder)
            return SwiftOfficeCore.XMLDocument(root: preserved)
        }

        var tableAttrs: [(String, String)] = [
            ("xmlns", SpreadsheetXML.namespace),
            ("id", String(uniqueAttrID)),
            ("name", finalTableName),
            ("displayName", finalTableName),
            ("ref", normRange.description),
            ("headerRowCount", table.hasHeaderRow ? "1" : "0"),
            ("totalsRowCount", table.hasTotalsRow ? "1" : "0")
        ]
        if !table.hasTotalsRow { tableAttrs.append(("totalsRowShown", "0")) }
        var tableChildren: [SwiftOfficeCore.XMLElement] = []
        if let autoFilterEl { tableChildren.append(autoFilterEl) }
        tableChildren.append(colsEl)
        tableChildren.append(SwiftOfficeCore.XMLElement("tableStyleInfo", [
            ("name", "TableStyleMedium2"),
            ("showFirstColumn", "0"),
            ("showLastColumn", "0"),
            ("showRowStripes", "1"),
            ("showColumnStripes", "0")
        ]))
        return SwiftOfficeCore.XMLDocument(
            root: SwiftOfficeCore.XMLElement("table", tableAttrs, elements: tableChildren)
        )
    }

    func writeSparklinesSection(
        root: inout SwiftOfficeCore.XMLElement,
        original: Worksheet?
    ) throws {
        guard original?.sparklineGroups != sparklineGroups else { return }
        let wsOrder = SpreadsheetSchemaOrder.worksheet
        var otherExts = (root.firstChild(localName: "extLst")?.children(localName: "ext") ?? []).filter {
            $0[attribute: "uri"]?.uppercased() != SparklineXMLCodec.extensionURI.uppercased()
        }
        if !sparklineGroups.isEmpty {
            otherExts.append(try SparklineXMLCodec.serializeExtension(sparklineGroups))
        }
        root.replaceOrderedChild(
            "extLst",
            with: otherExts.isEmpty ? nil : SwiftOfficeCore.XMLElement("extLst", elements: otherExts),
            order: wsOrder
        )
    }
}
