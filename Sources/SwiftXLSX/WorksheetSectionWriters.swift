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
        original: Worksheet?,
        styles: inout SpreadsheetStyles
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
        var styleIDs: [Int: Int] = [:]
        for (range, style) in importedColumnStyles {
            let id = try style.map { try styles.id(for: Cell(.blank, style: $0)) }
            for column in range { styleIDs[column] = id }
        }
        var colIndices = Set(columnWidths.keys)
        colIndices.formUnion(styleIDs.keys)
        colIndices.formUnion(hiddenColumns)
        colIndices.formUnion(existingColAttrs.keys)
        var columns = [SwiftOfficeCore.XMLElement]()
        for index in colIndices.sorted() {
            guard (1...CellAddress.maxColumn).contains(index) else {
                throw OfficeError.invalidAddress(String(index))
            }
            if !importedColumnStyles.isEmpty, let last = columns.indices.last,
               columns[last][attribute: "max"] == String(index - 1),
               columnWidths[index] == columnWidths[index - 1], styleIDs[index] == styleIDs[index - 1],
               hiddenColumns.contains(index) == hiddenColumns.contains(index - 1),
               existingColAttrs[index] == nil, existingColAttrs[index - 1] == nil {
                columns[last][attribute: "max"] = String(index)
                continue
            }
            var attrs: [(String, String)] = [("min", String(index)), ("max", String(index))]
            if let id = styleIDs[index] { attrs.append(("style", String(id))) }
            if let width = columnWidths[index] {
                guard (0...255).contains(width) || original?.columnWidths[index] == width else {
                    throw OfficeError.invalidCell("Invalid column width")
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
        part: String,
        original: Worksheet?,
        styles: inout SpreadsheetStyles,
        package: inout OPCPackage
    ) throws {
        let wsOrder = SpreadsheetSchemaOrder.worksheet
        if original?.autoFilterRange != autoFilterRange {
            let afNode = autoFilterRange.map {
                SwiftOfficeCore.XMLElement("autoFilter", [("ref", $0.description)])
            }
            root.replaceOrderedChild("autoFilter", with: afNode, order: wsOrder)
        }
        if original?.mergedRanges != mergedRanges {
            // Excel does not merge a single cell.
            let mergeNodes = mergedRanges.filter { $0.normalized.start != $0.normalized.end }.map {
                SwiftOfficeCore.XMLElement("mergeCell", [("ref", $0.description)])
            }
            let merges = SwiftOfficeCore.XMLElement(
                "mergeCells",
                [("count", String(mergeNodes.count))],
                elements: mergeNodes
            )
            root.replaceOrderedChild("mergeCells", with: mergeNodes.isEmpty ? nil : merges, order: wsOrder)
        }
        if !hasSameConditionalFormats(as: original) {
            try writeConditionalFormats(into: &root, styles: &styles)
            if let original { try updateRulesOfPivotTables(on: part, original: original, package: &package) }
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
        let relationships = package.relationshipsByPart[normPart] ?? []
        let relationshipsByID = Dictionary(relationships.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var linkNodes = [SwiftOfficeCore.XMLElement]()
        var written = Set<CellAddress>()
        var keptIDs = Set<String>()
        // A link that still applies to all its cells keeps its element, with its tip and its kind of target.
        for node in root.firstChild(localName: "hyperlinks")?.children(localName: "hyperlink") ?? [] {
            guard let reference = node[attribute: "ref"],
                  let target = Self.hyperlinkTarget(of: node, relationships: relationshipsByID) else { continue }
            let start = (try? CellRange(reference))?.start
            let isLargeRange = start.map { hyperlinkRanges[$0]?.description == reference } ?? false
            let addresses = isLargeRange ? [start].compactMap(\.self) : Self.resolveHyperlinkAddresses(ref: reference)
            guard !addresses.isEmpty,
                  addresses.allSatisfy({ (effectiveCells[$0]?.hyperlink).isExactly(target) && !written.contains($0) }) else {
                continue
            }
            written.formUnion(addresses)
            if let id = node.attribute(localName: "id") { keptIDs.insert(id) }
            linkNodes.append(node)
        }
        package.relationshipsByPart[normPart]?.removeAll {
            $0.type.hasSuffix("/hyperlink") && !keptIDs.contains($0.id)
        }
        for addr in effectiveCells.keys.sorted() where !written.contains(addr) {
            guard let target = effectiveCells[addr]?.hyperlink, !target.isEmpty else { continue }
            let reference = hyperlinkRanges[addr]?.description ?? addr.description
            guard Self.isExternalLink(target) else {
                let location = target.hasPrefix("#") ? String(target.dropFirst()) : target
                linkNodes.append(
                    SwiftOfficeCore.XMLElement("hyperlink", [("ref", reference), ("location", location)])
                )
                continue
            }
            let parts = target.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)
            let rid = package.addRelationship(
                from: part,
                type: OPCRelationshipTypes.hyperlink,
                target: parts[0].replacingOccurrences(of: " ", with: "%20"),
                isExternal: true
            )
            var attrs: [(String, String)] = [("ref", reference), ("r:id", rid)]
            if parts.count > 1, !parts[1].isEmpty { attrs.append(("location", String(parts[1]))) }
            linkNodes.append(SwiftOfficeCore.XMLElement("hyperlink", attrs))
        }
        root.replaceOrderedChild(
            "hyperlinks",
            with: linkNodes.isEmpty ? nil : SwiftOfficeCore.XMLElement("hyperlinks", elements: linkNodes),
            order: wsOrder
        )
    }

    /// Tells an address or a file from a place in the workbook: `Sheet1!A1`, `'My sheet'!A1`, `A1:B2`, a defined
    /// name, or anything after `#`.
    package static func isExternalLink(_ target: String) -> Bool {
        if target.hasPrefix("#") || target.hasPrefix("'") { return false }
        let path = target.prefix { $0 != "#" }
        if path.contains("/") || path.contains("\\") { return true }
        if (try? CellRange(String(path))) != nil { return false }
        if let colon = path.firstIndex(of: ":") {
            let scheme = path[..<colon], rest = path[path.index(after: colon)...]
            let isColumnRange = [scheme, rest].allSatisfy { (1...3).contains($0.count) && $0.allSatisfy(\.isLetter) }
            return !isColumnRange && scheme.first?.isLetter == true
                && scheme.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "+-.".contains($0)) }
        }
        if path.contains("!") || path.contains("[") { return false }
        guard let dot = path.lastIndex(of: "."), dot != path.startIndex else { return false }
        let fileExtension = path[path.index(after: dot)...]
        return (2...5).contains(fileExtension.count) && fileExtension.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
    }

    private static func didHyperlinksChange(
        original: Worksheet?,
        effectiveCells: [CellAddress: Cell]
    ) -> Bool {
        guard let orig = original else {
            return effectiveCells.values.contains { $0.hyperlink != nil }
        }
        for (addr, cell) in effectiveCells where cell.hyperlink != nil && !(orig.cells[addr]?.hyperlink).isExactly(cell.hyperlink) {
            return true
        }
        for (addr, cell) in orig.cells where cell.hyperlink != nil && !(effectiveCells[addr]?.hyperlink).isExactly(cell.hyperlink) {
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
        let setup = pageSetup ?? WorksheetPageSetup()
        let marginsEl = setup.margins.map { m in
            SwiftOfficeCore.XMLElement("pageMargins", [
                ("left", String(m.left)),
                ("right", String(m.right)),
                ("top", String(m.top)),
                ("bottom", String(m.bottom)),
                ("header", String(m.header)),
                ("footer", String(m.footer))
            ])
        }
        root.replaceOrderedChild("pageMargins", with: marginsEl, order: wsOrder)

        // Attributes that the model does not know, such as the printer settings, stay unless the setup is removed.
        var setupEl = (pageSetup == nil ? nil : root.firstChild(localName: "pageSetup"))
            ?? SwiftOfficeCore.XMLElement("pageSetup")
        if original?.pageSetup?.paperSize != setup.paperSize {
            (setupEl[attribute: "paperWidth"], setupEl[attribute: "paperHeight"]) = (nil, nil)
        }
        setupEl[attribute: "paperSize"] = setup.paperSize.map(String.init)
        setupEl[attribute: "scale"] = setup.scale.map(String.init)
        setupEl[attribute: "fitToWidth"] = setup.fitToWidth.map(String.init)
        setupEl[attribute: "fitToHeight"] = setup.fitToHeight.map(String.init)
        setupEl[attribute: "orientation"] = setup.orientation == .default ? nil : setup.orientation.rawValue
        root.replaceOrderedChild("pageSetup", with: setupEl.attributes.isEmpty ? nil : setupEl, order: wsOrder)

        let old = original?.pageSetup
        guard old?.fitToWidth != setup.fitToWidth || old?.fitToHeight != setup.fitToHeight else { return }
        let fits = setup.fitToWidth != nil || setup.fitToHeight != nil
        var sheetPr = root.firstChild(localName: "sheetPr") ?? SwiftOfficeCore.XMLElement("sheetPr")
        var fitEl = sheetPr.firstChild(localName: "pageSetUpPr") ?? SwiftOfficeCore.XMLElement("pageSetUpPr")
        fitEl[attribute: "fitToPage"] = fits ? "1" : nil
        sheetPr.replaceOrderedChild(
            "pageSetUpPr", with: fitEl.attributes.isEmpty ? nil : fitEl, order: SpreadsheetSchemaOrder.sheetPr
        )
        let isEmpty = sheetPr.attributes.isEmpty && sheetPr.children.isEmpty
        root.replaceOrderedChild("sheetPr", with: isEmpty ? nil : sheetPr, order: wsOrder)
    }

    func writeDrawingSection(
        reserved: SpreadsheetPartPaths,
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
            || (original.map { $0.drawings != drawings || $0.preservedDrawingAnchors != preservedDrawingAnchors }
                ?? !(drawings.isEmpty && preservedDrawingAnchors.isEmpty))
        guard drawingsModified else { return }

        let wsOrder = SpreadsheetSchemaOrder.worksheet
        let oldDrawingParts = (package.relationshipsByPart[normPart] ?? [])
            .filter { !$0.isExternal && $0.type.hasSuffix("/drawing") }
            .map { OPCPackage.resolveTarget($0.target, relativeTo: part) }
        // Appending leaves the original anchors in place, including links on pictures and chart frames.
        if let original, oldDrawingParts.count == 1, let path = oldDrawingParts.first,
           drawings.count > original.drawings.count, drawings.starts(with: original.drawings),
           preservedDrawingAnchors == original.preservedDrawingAnchors,
           zip(drawings, original.drawings).allSatisfy({ !$0.isAuthored && $0.chartXML == $1.chartXML }),
           let existing = try package.xmlPart(path, limits: limits)?.root {
            let appended = try writeDrawingPart(
                paths: reserved, drawingPart: path, package: &package, limits: limits, nextMediaID: &nextMediaID,
                nextChartID: &nextChartID, appendingTo: (existing, original.drawings.count)
            )
            try package.setXMLPart(path, contentType: nil, document: appended)
            return
        }
        package.relationshipsByPart[normPart]?.removeAll { $0.type.hasSuffix("/drawing") }
        for oldDP in oldDrawingParts {
            Workbook.purgePart(oldDP, from: &package)
        }
        guard !drawings.isEmpty || !preservedDrawingAnchors.isEmpty else {
            root.replaceOrderedChild("drawing", with: nil, order: wsOrder)
            return
        }
        while reserved.contains("/xl/drawings/drawing\(nextDrawingID).xml") { nextDrawingID += 1 }
        let drawingPart = "/xl/drawings/drawing\(nextDrawingID).xml"
        nextDrawingID += 1
        package.relationshipsByPart[drawingPart] = nil
        try relatePreserved(
            (preservedDrawingAnchors + drawings.compactMap(\.nonVisualProperties)).flatMap(\.relationships),
            to: drawingPart, isCopy: original == nil, package: &package, limits: limits
        )
        let drawingDoc = try writeDrawingPart(
            paths: reserved, drawingPart: drawingPart,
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
        reserved: SpreadsheetPartPaths,
        part: String,
        normPart: String,
        root: inout SwiftOfficeCore.XMLElement,
        original: Worksheet?,
        limits: SecurityLimits,
        package: inout OPCPackage,
        nextCommentsID: inout Int
    ) throws {
        guard original?.comments != comments else { return }
        if let original { try updateThreads(of: normPart, original: original, limits: limits, in: &package) }
        let wsOrder = SpreadsheetSchemaOrder.worksheet
        let oldCommentParts = (package.relationshipsByPart[normPart] ?? [])
            .filter {
                !$0.isExternal && ($0.type.hasSuffix("/comments") || $0.type.hasSuffix("/vmlDrawing"))
            }
            .map { OPCPackage.resolveTarget($0.target, relativeTo: part) }
        if let original, !original.comments.isEmpty, comments.count > original.comments.count,
           original.comments.allSatisfy({ comments[$0.key] == $0.value }), oldCommentParts.count == 2,
           let vml = oldCommentParts.first(where: { $0.lowercased().hasSuffix(".vml") }),
           let notes = oldCommentParts.first(where: { $0 != vml }),
           let doc = try package.xmlPart(notes, limits: limits), doc.root.localName == "comments",
           doc.root.firstChild(localName: "authors") != nil, doc.root.firstChild(localName: "commentList") != nil,
           let bytes = try package.partData(vml, limits: limits), let boxes = String(data: bytes, encoding: .utf8),
           boxes.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("</xml>"), boxes.contains("_x0000_t202") {
            var added = self
            added.comments = comments.filter { original.comments[$0.key] == nil }
            try package.setXMLPart(notes, contentType: nil, document: added.buildCommentsXML(appendingTo: doc))
            package.setBinaryPart(vml, data: Data(added.buildCommentsVML(appendingTo: boxes).utf8))
            return
        }
        package.relationshipsByPart[normPart]?.removeAll {
            $0.type.hasSuffix("/comments") || $0.type.hasSuffix("/vmlDrawing")
        }
        for oldCP in oldCommentParts {
            Workbook.purgePart(oldCP, from: &package)
        }
        // Strict workbooks name the drawing of the notes inside alternate content.
        root.children.removeAll {
            guard case .element(let element) = $0, element.localName == "AlternateContent" else { return false }
            return element.elementChildren.contains { $0.firstChild(localName: "legacyDrawing") != nil }
        }
        guard !comments.isEmpty || !preservedNonNoteVMLFragments.isEmpty else {
            root.replaceOrderedChild("legacyDrawing", with: nil, order: wsOrder)
            return
        }
        while reserved.contains("/xl/comments\(nextCommentsID).xml")
            || reserved.contains("/xl/drawings/vmlDrawing\(nextCommentsID).vml") {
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
        try relatePreserved(preservedVMLRelationships, to: vmlPart, isCopy: original == nil, package: &package, limits: limits)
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

    /// The part of a table repeats the texts of its totals row.
    func rewritesTables(of original: Worksheet?) -> Bool {
        original?.tables != tables || tables.contains { $0.totals(in: cells) != $0.totals(in: original?.cells ?? [:]) }
    }

    func writeTablesSection(
        reserved: SpreadsheetPartPaths,
        part: String,
        normPart: String,
        root: inout SwiftOfficeCore.XMLElement,
        original: Worksheet?,
        package: inout OPCPackage,
        nextTableFileID: inout Int,
        usedTableNumericIDs: inout Set<Int>,
        usedTableNamesLower: inout Set<String>
    ) throws {
        guard rewritesTables(of: original) else { return }
        let wsOrder = SpreadsheetSchemaOrder.worksheet
        let retained = Set(tables.compactMap(\.sourcePath))
        var links = [String: String]()
        for rel in package.relationshipsByPart[normPart] ?? [] where !rel.isExternal && rel.type.hasSuffix("/table") {
            let path = OPCPackage.resolveTarget(rel.target, relativeTo: part)
            if retained.contains(path) {
                links[path] = rel.id
            } else {
                package.relationshipsByPart[normPart]?.removeAll { $0.id == rel.id }
                Workbook.purgePart(path, from: &package)
            }
        }
        guard !tables.isEmpty else {
            root.replaceOrderedChild("tableParts", with: nil, order: wsOrder)
            return
        }
        var tpElements: [SwiftOfficeCore.XMLElement] = []
        for table in tables {
            let tablePart: String
            let uniqueAttrID: Int
            let existingLink = table.sourcePath.flatMap { links.removeValue(forKey: $0) }
            if let path = table.sourcePath, existingLink != nil {
                tablePart = path
                uniqueAttrID = table.sourceTableElement?[attribute: "id"].flatMap(Int.init) ?? nextTableFileID
            } else {
                while reserved.contains("/xl/tables/table\(nextTableFileID).xml") { nextTableFileID += 1 }
                tablePart = "/xl/tables/table\(nextTableFileID).xml"
                var candidate = nextTableFileID
                nextTableFileID += 1
                while usedTableNumericIDs.contains(candidate) { candidate += 1 }
                uniqueAttrID = candidate
            }
            usedTableNumericIDs.insert(uniqueAttrID)
            let baseCleanName = Workbook.sanitizeTableIdentifier(table.name, fallbackIndex: uniqueAttrID)
            var finalTableName = baseCleanName
            var nameSuffix = 2
            while !usedTableNamesLower.insert(finalTableName.lowercased()).inserted {
                finalTableName = "\(baseCleanName)_\(nameSuffix)"
                nameSuffix += 1
            }

            var table = table
            // The formats of a table are numbers of entries in the styles of its workbook.
            if existingLink == nil, let source = table.sourceTableElement,
               try table.sourcePath.flatMap({ try package.xmlPart($0)?.root }) != source {
                table.sourceTableElement = source.removingFormatNumbers()
            }
            let tableDoc = Self.buildTablePartDocument(
                table: table,
                uniqueAttrID: uniqueAttrID,
                finalTableName: finalTableName,
                colNames: table.columnNames,
                totals: table.totals(in: cells),
                oldTotals: table.totals(in: original?.cells ?? [:])
            )
            try package.setXMLPart(
                tablePart,
                contentType: SpreadsheetXML.content + "table+xml",
                document: tableDoc
            )
            let tRid = existingLink ?? package.addRelationship(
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
        colNames: [String],
        totals: [TableTotal],
        oldTotals: [TableTotal]
    ) -> SwiftOfficeCore.XMLDocument {
        var normRange = table.range.normalized
        // Excel repairs a table without a data row. It keeps an empty one itself.
        let isEmpty = table.hasHeaderRow && !table.hasTotalsRow && normRange.rowCount == 1 && normRange.end.row < CellAddress.maxRow
        if isEmpty {
            normRange = CellRange(
                uncheckedStart: normRange.start, end: CellAddress(uncheckedRow: normRange.end.row + 1, column: normRange.end.column)
            )
        }
        let existingCols = table.sourceTableElement?
            .firstChild(localName: "tableColumns")?
            .children(localName: "tableColumn") ?? []
        // Query fields refer to stable tableColumn IDs, which need not be consecutive.
        var used = Set(existingCols.compactMap { $0[attribute: "id"].flatMap(Int.init) })
        var nextID = 1
        let byName = Dictionary(existingCols.compactMap { column in
            column[attribute: "name"].map { ($0.lowercased(), column) }
        }, uniquingKeysWith: { first, _ in first })
        let encoded = SpreadsheetXML.escapeAttribute
        let colElements = colNames.enumerated().map { index, name in
            let encodedName = encoded(name), known = byName[encodedName.lowercased()]
            var column = known ?? SwiftOfficeCore.XMLElement("tableColumn")
            if known == nil {
                while used.contains(nextID) { nextID += 1 }
                used.insert(nextID)
                column[attribute: "id"] = String(nextID)
            }
            column[attribute: "name"] = encodedName
            if index < totals.count, known == nil || totals[index] != oldTotals[index] {
                totals[index].write(to: &column, name: name, table: finalTableName, label: totals[index].label.map(encoded))
            }
            return column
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
        let element = try sparklineGroups.isEmpty ? nil : SparklineXMLCodec.serializeExtension(sparklineGroups)
        Self.replaceExtension(SparklineXMLCodec.extensionURI, with: element, in: &root)
    }

    static func replaceExtension(
        _ uri: String, with element: SwiftOfficeCore.XMLElement?, in root: inout SwiftOfficeCore.XMLElement
    ) {
        var extensions = root.firstChild(localName: "extLst")?.children(localName: "ext") ?? []
        let isOwn = { (ext: SwiftOfficeCore.XMLElement) in ext[attribute: "uri"]?.uppercased() == uri.uppercased() }
        let place = extensions.firstIndex(where: isOwn) ?? extensions.endIndex
        extensions.removeAll(where: isOwn)
        if let element { extensions.insert(element, at: place) }
        root.replaceOrderedChild(
            "extLst",
            with: extensions.isEmpty ? nil : SwiftOfficeCore.XMLElement("extLst", elements: extensions),
            order: SpreadsheetSchemaOrder.worksheet
        )
    }
}

private extension SwiftOfficeCore.XMLElement {
    func removingFormatNumbers() -> Self {
        var result = self
        for attribute in attributes where attribute.localName.lowercased().hasSuffix("dxfid") { result[attribute: attribute.name] = nil }
        result.children = children.compactMap { child in
            guard case .element(let element) = child else { return child }
            // Filtering or sorting by a color means nothing without the format that has it.
            let needsFormat = ["colorFilter", "sortCondition"].contains(element.localName) && element[attribute: "dxfId"] != nil
            let rest = element.removingFormatNumbers()
            let isEmptied = ["filterColumn", "sortState"].contains(element.localName) && rest.elementChildren.isEmpty
            return needsFormat || isEmptied ? nil : .element(rest)
        }
        return result
    }
}
