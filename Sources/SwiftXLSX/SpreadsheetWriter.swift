import Foundation
import SwiftOfficeCore
import SwiftOfficeRender

struct SharedStringTable {
    private var items: [SwiftOfficeCore.XMLElement] = []
    private var indexByEscapedText: [String: Int] = [:]
    private(set) var totalReferences: Int = 0

    var isEmpty: Bool { items.isEmpty }

    init(_ existingRoot: SwiftOfficeCore.XMLElement?) {
        guard let existingRoot else { return }
        let siNodes = existingRoot.children(localName: "si")
        items = siNodes
        for (idx, si) in siNodes.enumerated() {
            // Only index simple single-`<t>` entries so rich-text `<r>` runs are never conflated with plain strings
            let children = si.elementChildren
            if children.count == 1, children[0].localName == "t" {
                let raw = children[0].textContent
                if indexByEscapedText[raw] == nil {
                    indexByEscapedText[raw] = idx
                }
            }
        }
    }

    mutating func retainExistingReference() {
        totalReferences += 1
    }

    mutating func intern(escapedText: String, preserveSpace: Bool) -> Int {
        totalReferences += 1
        if let existing = indexByEscapedText[escapedText] {
            return existing
        }
        let idx = items.count
        let attrs: [(String, String)] = preserveSpace ? [("xml:space", "preserve")] : []
        let si = SwiftOfficeCore.XMLElement("si", elements: [
            SwiftOfficeCore.XMLElement("t", attrs, text: escapedText)
        ])
        items.append(si)
        indexByEscapedText[escapedText] = idx
        return idx
    }

    func document() -> SwiftOfficeCore.XMLDocument {
        let root = SwiftOfficeCore.XMLElement(
            "sst",
            [
                ("xmlns", SpreadsheetXML.namespace),
                ("count", String(totalReferences)),
                ("uniqueCount", String(items.count))
            ],
            elements: items
        )
        return SwiftOfficeCore.XMLDocument(root: root)
    }
}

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

        let wbOrder = SpreadsheetSchemaOrder.workbook
        var wbPr = root.firstChild(localName: "workbookPr") ?? SwiftOfficeCore.XMLElement("workbookPr")
        wbPr[attribute: "date1904"] = uses1904DateSystem ? "1" : "0"
        root.replaceOrderedChild("workbookPr", with: wbPr, order: wbOrder)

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
            Self.purgePart(part, from: &package)
            removed.insert(rid)
        }
        // A stale calculation chain can refer to deleted formulas. Ask Excel to rebuild it on open.
        for rel in package.relationships(for: path) where rel.type.hasSuffix("/calcChain") {
            if !rel.isExternal {
                let part = OPCPackage.resolveTarget(rel.target, relativeTo: path)
                Self.purgePart(part, from: &package)
            }
            removed.insert(rel.id)
        }
        let normWorkbookPath = OPCPackage.normalizePartPath(path)
        package.relationshipsByPart[normWorkbookPath]?.removeAll { removed.contains($0.id) }

        let stylePath = source?.stylePath ?? "/xl/styles.xml"
        if source?.stylePath == nil && !package.relationships(for: path).contains(where: { $0.type.hasSuffix("/styles") }) {
            package.addRelationship(
                from: path,
                type: OPCNamespaces.relationships + "/styles",
                target: OPCPackage.relativeTarget(to: stylePath, from: path)
            )
        }
        let themePalette = source?.themePalette ?? SpreadsheetStyles.defaultThemePalette
        var styles = SpreadsheetStyles(try package.xmlPart(stylePath, limits: limits)?.root, themePalette: themePalette)

        let sstPath = source?.sharedStringsPath ?? "/xl/sharedStrings.xml"
        var sst = SharedStringTable(try package.xmlPart(sstPath, limits: limits)?.root)

        var nodes = [SwiftOfficeCore.XMLElement]()
        var nextID = 1
        var usedPaths = Set<String>()

        var nextTableFileID = 1
        while package.hasPart("/xl/tables/table\(nextTableFileID).xml") { nextTableFileID += 1 }
        var usedTableNumericIDs = Self.collectExistingTableIDs(in: package, limits: limits)
        var usedTableNamesLower = Set<String>()
        for (sIdx, s) in sheets.enumerated() {
            guard let sp = s.sourcePath, source?.originals[sp]?.tables == s.tables else { continue }
            for t in s.tables {
                usedTableNamesLower.insert(Self.sanitizeTableIdentifier(t.name, fallbackIndex: sIdx + 1).lowercased())
            }
        }

        var nextMediaID = 1
        var nextChartID = 1
        var nextDrawingID = 1
        while package.hasPart("/xl/drawings/drawing\(nextDrawingID).xml") { nextDrawingID += 1 }
        var nextCommentsID = 1
        while package.hasPart("/xl/comments\(nextCommentsID).xml") { nextCommentsID += 1 }
        var wroteDynamicArrayMetadata = false

        for sheet in sheets {
            var node: SwiftOfficeCore.XMLElement
            let part: String
            if let original = sheet.sourcePath, let rid = originalRIDs[original],
               let old = oldNodes[rid], !usedPaths.contains(original) {
                node = old
                part = original
            } else {
                while usedIDs.contains(nextID) || package.hasPart("/xl/worksheets/sheet\(nextID).xml") {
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
            var hasSheetDynamicArray = false
            let xml = try sheet.writeWorksheetParts(
                part: part,
                original: originalSheet,
                root: oldRoot,
                package: &package,
                styles: &styles,
                sst: &sst,
                epoch1904: uses1904DateSystem,
                sameEpoch: source?.epoch1904 == uses1904DateSystem,
                limits: limits,
                nextTableFileID: &nextTableFileID,
                usedTableNumericIDs: &usedTableNumericIDs,
                usedTableNamesLower: &usedTableNamesLower,
                nextMediaID: &nextMediaID,
                nextChartID: &nextChartID,
                nextDrawingID: &nextDrawingID,
                nextCommentsID: &nextCommentsID,
                hasDynamicArray: &hasSheetDynamicArray
            )
            if hasSheetDynamicArray { wroteDynamicArrayMetadata = true }
            try package.setXMLPart(
                part,
                contentType: SpreadsheetXML.content + "worksheet+xml",
                document: SwiftOfficeCore.XMLDocument(root: xml)
            )
        }
        root.replaceOrderedChild(
            "sheets",
            with: SwiftOfficeCore.XMLElement("sheets", elements: nodes),
            order: wbOrder
        )

        var definedNameElements: [SwiftOfficeCore.XMLElement] = []
        // Restore preserved hidden/system defined names (`_xlnm._FilterDatabase`, `_xlnm.Print_Area`, etc.)
        if let hiddenList = source?.hiddenDefinedNames {
            for entry in hiddenList {
                var el = entry.element
                if let sName = entry.sheetName {
                    if let newIdx = sheets.firstIndex(where: { $0.name.caseInsensitiveCompare(sName) == .orderedSame }) {
                        el[attribute: "localSheetId"] = String(newIdx)
                        definedNameElements.append(el)
                    }
                } else {
                    definedNameElements.append(el)
                }
            }
        }
        for key in definedNames.keys.sorted() {
            if let expr = definedNames[key], !expr.isEmpty {
                let clean = expr.hasPrefix("=") ? String(expr.dropFirst()) : expr
                let xmlExpr = ExcelNameNormalizer.qualifyFormulaForXML(clean)
                definedNameElements.append(SwiftOfficeCore.XMLElement("definedName", [("name", key)], text: xmlExpr))
            }
        }
        for (sheetIdx, sheet) in sheets.enumerated() {
            for key in sheet.definedNames.keys.sorted() {
                if let expr = sheet.definedNames[key], !expr.isEmpty {
                    let clean = expr.hasPrefix("=") ? String(expr.dropFirst()) : expr
                    let xmlExpr = ExcelNameNormalizer.qualifyFormulaForXML(clean)
                    definedNameElements.append(
                        SwiftOfficeCore.XMLElement("definedName", [("name", key), ("localSheetId", String(sheetIdx))], text: xmlExpr)
                    )
                }
            }
        }
        root.replaceOrderedChild(
            "definedNames",
            with: definedNameElements.isEmpty ? nil : SwiftOfficeCore.XMLElement("definedNames", elements: definedNameElements),
            order: wbOrder
        )

        var calc = root.firstChild(localName: "calcPr") ?? SwiftOfficeCore.XMLElement("calcPr")
        calc[attribute: "fullCalcOnLoad"] = "1"
        root.replaceOrderedChild("calcPr", with: calc, order: wbOrder)

        if wroteDynamicArrayMetadata {
            let metadataPath = "/xl/metadata.xml"
            if !package.relationships(for: path).contains(where: { $0.type.hasSuffix("/sheetMetadata") }) {
                package.addRelationship(
                    from: path,
                    type: OPCNamespaces.relationships + "/sheetMetadata",
                    target: OPCPackage.relativeTarget(to: metadataPath, from: path)
                )
            }
            let existingMeta = try? package.xmlPart(metadataPath, limits: limits)?.root
            let alreadyHasXLDAPR = existingMeta?.firstChild(localName: "metadataTypes")?
                .children(localName: "metadataType")
                .contains { $0[attribute: "name"] == "XLDAPR" } ?? false
            if !alreadyHasXLDAPR {
                try package.setXMLPart(
                    metadataPath,
                    contentType: SpreadsheetXML.content + "sheetMetadata+xml",
                    document: Self.buildDynamicArrayMetadataDocument()
                )
            }
        }

        if !sst.isEmpty {
            if !package.relationships(for: path).contains(where: { $0.type.hasSuffix("/sharedStrings") }) {
                package.addRelationship(
                    from: path,
                    type: OPCNamespaces.relationships + "/sharedStrings",
                    target: OPCPackage.relativeTarget(to: sstPath, from: path)
                )
            }
            try package.setXMLPart(
                sstPath,
                contentType: SpreadsheetXML.content + "sharedStrings+xml",
                document: sst.document()
            )
        }

        let mainContentType = variant.baseFormat == .xlsx
            ? variant.mainContentType
            : (SpreadsheetXML.content + "sheet.main+xml")
        let pivotsChanged = (source?.originalPivotTables ?? []) != pivotTables
        if pivotsChanged && pivotTables.isEmpty {
            root.replaceOrderedChild("pivotCaches", with: nil, order: wbOrder)
        }
        try package.setXMLPart(
            path,
            contentType: mainContentType,
            document: SwiftOfficeCore.XMLDocument(root: root)
        )
        if pivotsChanged {
            for partPath in Array(package.partPaths) {
                let lower = partPath.lowercased()
                if lower.hasPrefix("/xl/pivottables/") || lower.hasPrefix("/xl/pivotcache/") {
                    Self.purgePart(partPath, from: &package)
                }
            }
            package.relationshipsByPart[normWorkbookPath]?.removeAll { $0.type.hasSuffix("/pivotCacheDefinition") }
            for sheetPart in usedPaths {
                let normSP = OPCPackage.normalizePartPath(sheetPart)
                package.relationshipsByPart[normSP]?.removeAll { $0.type.hasSuffix("/pivotTable") }
            }
            if !pivotTables.isEmpty {
                try PivotTableEngine.serializeParts(for: pivotTables, workbook: self, into: &package)
                package.overrideContentTypes[normWorkbookPath] = mainContentType
            }
        }
        try package.setXMLPart(
            stylePath,
            contentType: SpreadsheetXML.content + "styles+xml",
            document: styles.document()
        )
        return try package.serialize(deterministicTimestamps: deterministicTimestamps, limits: limits)
    }

    fileprivate static func purgePart(_ part: String, from package: inout OPCPackage) {
        let norm = OPCPackage.normalizePartPath(part)
        package.removePart(norm)
        package.overrideContentTypes[norm] = nil
        package.relationshipsByPart[norm] = nil
    }

    private static func collectExistingTableIDs(in package: OPCPackage, limits: SecurityLimits) -> Set<Int> {
        var ids = Set<Int>()
        for partPath in package.partPaths where partPath.lowercased().hasPrefix("/xl/tables/") {
            if let tRoot = try? package.xmlPart(partPath, limits: limits)?.root,
               let id = tRoot[attribute: "id"].flatMap(Int.init) {
                ids.insert(id)
            }
        }
        return ids
    }

    fileprivate static func sanitizeTableIdentifier(_ raw: String, fallbackIndex: Int) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        var chars: [Character] = []
        chars.reserveCapacity(trimmed.count + 2)
        for ch in trimmed {
            if ch.isLetter || ch.isNumber || ch == "_" || ch == "." {
                chars.append(ch)
            } else {
                chars.append("_")
            }
        }
        var candidate = String(chars)
        if candidate.isEmpty {
            candidate = "Table\(fallbackIndex)"
        }
        if let first = candidate.first, first.isNumber || first == "." {
            candidate = "_" + candidate
        }
        if CellAddress.parseA1Cell(candidate) != nil {
            candidate = "_" + candidate
        }
        if candidate.count > 250 {
            candidate = String(candidate.prefix(250))
        }
        return candidate
    }

    private static func buildDynamicArrayMetadataDocument() -> SwiftOfficeCore.XMLDocument {
        let metaType = SwiftOfficeCore.XMLElement("metadataType", [
            ("name", "XLDAPR"),
            ("minSupportedVersion", "120000"),
            ("copy", "1"), ("pasteAll", "1"), ("pasteValues", "1"),
            ("merge", "1"), ("splitFirst", "1"), ("rowColShift", "1"),
            ("clearFormats", "1"), ("clearComments", "1"),
            ("assign", "1"), ("coerce", "1"), ("cellMeta", "1")
        ])
        let dynProps = SwiftOfficeCore.XMLElement("xda:dynamicArrayProperties", [
            ("fDynamic", "1"), ("fCollapsed", "0")
        ])
        let ext = SwiftOfficeCore.XMLElement("ext", [
            ("uri", "{bdbb8cdc-fa1e-496e-a857-3c3f30c029c3}")
        ], elements: [dynProps])
        let bkFuture = SwiftOfficeCore.XMLElement("bk", elements: [
            SwiftOfficeCore.XMLElement("extLst", elements: [ext])
        ])
        let bkCell = SwiftOfficeCore.XMLElement("bk", elements: [
            SwiftOfficeCore.XMLElement("rc", [("t", "1"), ("v", "0")])
        ])
        let root = SwiftOfficeCore.XMLElement("metadata", [
            ("xmlns", SpreadsheetXML.namespace),
            ("xmlns:xda", SpreadsheetXML.dynamicArrayNamespace)
        ], elements: [
            SwiftOfficeCore.XMLElement("metadataTypes", [("count", "1")], elements: [metaType]),
            SwiftOfficeCore.XMLElement("futureMetadata", [("name", "XLDAPR"), ("count", "1")], elements: [bkFuture]),
            SwiftOfficeCore.XMLElement("cellMetadata", [("count", "1")], elements: [bkCell])
        ])
        return SwiftOfficeCore.XMLDocument(root: root)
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
    fileprivate func writeWorksheetParts(
        part: String,
        original: Worksheet?,
        root: SwiftOfficeCore.XMLElement?,
        package: inout OPCPackage,
        styles: inout SpreadsheetStyles,
        sst: inout SharedStringTable,
        epoch1904: Bool,
        sameEpoch: Bool,
        limits: SecurityLimits,
        nextTableFileID: inout Int,
        usedTableNumericIDs: inout Set<Int>,
        usedTableNamesLower: inout Set<String>,
        nextMediaID: inout Int,
        nextChartID: inout Int,
        nextDrawingID: inout Int,
        nextCommentsID: inout Int,
        hasDynamicArray: inout Bool
    ) throws -> SwiftOfficeCore.XMLElement {
        var root = root ?? SwiftOfficeCore.XMLElement("worksheet")
        if root[attribute: "xmlns"] == nil { root[attribute: "xmlns"] = SpreadsheetXML.namespace }
        if root[attribute: "xmlns:r"] == nil { root[attribute: "xmlns:r"] = OPCNamespaces.relationships }
        let wsOrder = SpreadsheetSchemaOrder.worksheet
        let normPart = OPCPackage.normalizePartPath(part)

        // Pre-synchronize table header cells when tables are present so Excel never repairs mismatched headers
        var effectiveCells = cells
        var resolvedTableColumnNames: [[String]] = []
        if !tables.isEmpty {
            for table in tables {
                let normRange = table.range.normalized
                let colCount = normRange.columnCount
                var usedColNamesLower = Set<String>()
                var names: [String] = []
                names.reserveCapacity(colCount)
                for cIdx in 0..<colCount {
                    let headerAddr = CellAddress(uncheckedRow: normRange.start.row, column: normRange.start.column + cIdx)
                    var candidate: String
                    if cIdx < table.columnNames.count, !table.columnNames[cIdx].trimmingCharacters(in: .whitespaces).isEmpty {
                        candidate = table.columnNames[cIdx]
                    } else if table.hasHeaderRow, case .text(let cellText)? = effectiveCells[headerAddr]?.value,
                              !cellText.trimmingCharacters(in: .whitespaces).isEmpty {
                        candidate = cellText
                    } else {
                        candidate = "Column\(cIdx + 1)"
                    }
                    var uniqueCol = candidate
                    var suffix = 2
                    while !usedColNamesLower.insert(uniqueCol.lowercased()).inserted {
                        uniqueCol = "\(candidate)_\(suffix)"
                        suffix += 1
                    }
                    names.append(uniqueCol)
                    if table.hasHeaderRow {
                        if var existingHeader = effectiveCells[headerAddr] {
                            if existingHeader.value != .text(uniqueCol) {
                                existingHeader.value = .text(uniqueCol)
                                effectiveCells[headerAddr] = existingHeader
                            }
                        } else {
                            effectiveCells[headerAddr] = Cell(.text(uniqueCol))
                        }
                    }
                }
                resolvedTableColumnNames.append(names)
            }
        }

        // 1. sheetPr (tabColor)
        if original?.tabColor != tabColor {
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

        // 2. sheetViews (freezePane — preserves existing sheetView attributes such as showGridLines / zoomScale)
        if original?.freezePane != freezePane {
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
                view.replaceOrderedChild(
                    "selection",
                    with: SwiftOfficeCore.XMLElement("selection", [
                        ("pane", activePane),
                        ("activeCell", topLeft.description),
                        ("sqref", topLeft.description)
                    ]),
                    order: svOrder
                )
                views.replaceOrderedChild("sheetView", with: view, order: ["sheetView": 10])
                root.replaceOrderedChild("sheetViews", with: views, order: wsOrder)
            } else if var views = root.firstChild(localName: "sheetViews"),
                      var view = views.firstChild(localName: "sheetView") {
                view.replaceOrderedChild("pane", with: nil, order: svOrder)
                views.replaceOrderedChild("sheetView", with: view, order: ["sheetView": 10])
                root.replaceOrderedChild("sheetViews", with: views, order: wsOrder)
            }
        }

        // 3. sheetData & single-pass dimension computation
        var oldRows = [Int: SwiftOfficeCore.XMLElement]()
        var previous = 0
        for row in root.firstChild(localName: "sheetData")?.children(localName: "row") ?? [] {
            previous = row[attribute: "r"].flatMap(Int.init) ?? previous + 1
            oldRows[previous] = row
        }

        var rowBuckets: [Int: [CellAddress]] = [:]
        var rowMax = 1
        var colMax = 1
        for addr in effectiveCells.keys {
            rowBuckets[addr.row, default: []].append(addr)
            if addr.row > rowMax { rowMax = addr.row }
            if addr.column > colMax { colMax = addr.column }
        }
        for merge in mergedRanges {
            let norm = merge.normalized
            if norm.end.row > rowMax { rowMax = norm.end.row }
            if norm.end.column > colMax { colMax = norm.end.column }
        }

        let retainedOldRows = oldRows.keys.filter { r in
            rowBuckets[r] != nil || rowHeights[r] != nil || hiddenRows.contains(r) ||
            (oldRows[r]?[attribute: "s"] != nil)
        }
        var allRowIndices = Set(rowBuckets.keys)
        allRowIndices.formUnion(retainedOldRows)
        allRowIndices.formUnion(rowHeights.keys)
        allRowIndices.formUnion(hiddenRows)

        let hasExistingRows = !oldRows.isEmpty
        let hasRowHeights = !rowHeights.isEmpty
        let hasHiddenRows = !hiddenRows.isEmpty
        let isFreshSheet = original == nil && !hasExistingRows

        var rows = [SwiftOfficeCore.XMLElement]()
        rows.reserveCapacity(allRowIndices.count)
        for index in allRowIndices.sorted() {
            guard (1...CellAddress.maxRow).contains(index) else { throw SpreadsheetError.invalidAddress(String(index)) }
            if isFreshSheet {
                var rowAttrs: [XMLAttribute] = [XMLAttribute("r", String(index))]
                if hasHiddenRows && hiddenRows.contains(index) {
                    rowAttrs.append(XMLAttribute("hidden", "1"))
                }
                if hasRowHeights, let height = rowHeights[index] {
                    guard (0...409.5).contains(height) else { throw SpreadsheetError.invalidCell("Invalid row height") }
                    rowAttrs.append(XMLAttribute("ht", String(height)))
                    rowAttrs.append(XMLAttribute("customHeight", "1"))
                }
                var rowChildren: [XMLChild] = []
                if var rowAddrs = rowBuckets[index] {
                    if rowAddrs.count > 1 { rowAddrs.sort() }
                    rowChildren.reserveCapacity(rowAddrs.count)
                    for address in rowAddrs {
                        guard let cell = effectiveCells[address] else { continue }
                        let cellNode = try cell.xml(
                            address,
                            styles: &styles,
                            sst: &sst,
                            epoch1904: epoch1904,
                            previousStyle: nil,
                            hasDynamicArray: &hasDynamicArray
                        )
                        rowChildren.append(.element(cellNode))
                    }
                }
                rows.append(SwiftOfficeCore.XMLElement("row", attributes: rowAttrs, children: rowChildren))
                continue
            }

            var row = oldRows[index] ?? SwiftOfficeCore.XMLElement("row")
            row[attribute: "r"] = String(index)
            row[attribute: "spans"] = nil
            row[attribute: "hidden"] = (hasHiddenRows && hiddenRows.contains(index)) ? "1" : nil
            if hasRowHeights, let height = rowHeights[index] {
                guard (0...409.5).contains(height) else { throw SpreadsheetError.invalidCell("Invalid row height") }
                row[attribute: "ht"] = String(height)
                row[attribute: "customHeight"] = "1"
            } else if row.attributes.count > 1 {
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
            if var rowAddrs = rowBuckets[index] {
                rowAddrs.sort()
                for address in rowAddrs {
                    guard let cell = effectiveCells[address] else { continue }
                    let old = original?.cells[address]
                    if var node = oldCells[address],
                       old == cell,
                       old?.isSpilledValue == cell.isSpilledValue,
                       old?.spillTargetRange == cell.spillTargetRange,
                       sameEpoch,
                       node.firstChild(localName: "f")?[attribute: "t"] != "shared" {
                        node[attribute: "r"] = address.description
                        if node[attribute: "t"] == "s" {
                            sst.retainExistingReference()
                        }
                        if node[attribute: "cm"] != nil {
                            hasDynamicArray = true
                        }
                        row.append(node)
                    } else {
                        let oldStyle = old?.style == cell.style ? oldCells[address]?[attribute: "s"] : nil
                        let cellNode = try cell.xml(
                            address,
                            styles: &styles,
                            sst: &sst,
                            epoch1904: epoch1904,
                            previousStyle: oldStyle,
                            hasDynamicArray: &hasDynamicArray
                        )
                        row.append(cellNode)
                    }
                }
            }
            for node in extra { row.append(node) }
            rows.append(row)
        }
        root.replaceOrderedChild(
            "sheetData",
            with: SwiftOfficeCore.XMLElement("sheetData", elements: rows),
            order: wsOrder
        )
        let end = try CellAddress(row: rowMax, column: colMax)
        root.replaceOrderedChild(
            "dimension",
            with: SwiftOfficeCore.XMLElement("dimension", [("ref", "A1:\(end)")]),
            order: wsOrder
        )

        // 4. cols (preserves existing style/outline attributes per column when updating widths/hidden)
        if original?.columnWidths != columnWidths || original?.hiddenColumns != hiddenColumns {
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
                    guard (0...255).contains(width) else { throw SpreadsheetError.invalidCell("Invalid column width") }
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

        // 5. autoFilter
        if original?.autoFilterRange != autoFilterRange {
            let afNode = autoFilterRange.map { SwiftOfficeCore.XMLElement("autoFilter", [("ref", $0.description)]) }
            root.replaceOrderedChild("autoFilter", with: afNode, order: wsOrder)
        }

        // 6. mergeCells
        if original?.mergedRanges != mergedRanges {
            let mergeNodes = mergedRanges.map { SwiftOfficeCore.XMLElement("mergeCell", [("ref", $0.description)]) }
            let merges = SwiftOfficeCore.XMLElement("mergeCells", [("count", String(mergeNodes.count))], elements: mergeNodes)
            root.replaceOrderedChild("mergeCells", with: mergeNodes.isEmpty ? nil : merges, order: wsOrder)
        }

        // 7. conditionalFormatting
        if original?.conditionalFormats != conditionalFormats {
            let cfElements = try buildConditionalFormattingElements(styles: &styles)
            root.replaceAllOrderedChildren("conditionalFormatting", with: cfElements, order: wsOrder)
        }

        // 8. dataValidations
        if original?.dataValidations != dataValidations {
            let dvNode = buildDataValidationsElement()
            root.replaceOrderedChild("dataValidations", with: dvNode, order: wsOrder)
        }

        // 9. hyperlinks
        let hyperlinksChanged: Bool = {
            guard let orig = original else {
                return effectiveCells.values.contains { $0.hyperlink != nil }
            }
            if orig.cells.count != effectiveCells.count {
                let oldMap = orig.cells.compactMapValues(\.hyperlink)
                let newMap = effectiveCells.compactMapValues(\.hyperlink)
                return oldMap != newMap
            }
            for (addr, cell) in effectiveCells where orig.cells[addr]?.hyperlink != cell.hyperlink {
                return true
            }
            for (addr, cell) in orig.cells where effectiveCells[addr]?.hyperlink != cell.hyperlink {
                return true
            }
            return false
        }()
        if hyperlinksChanged {
            package.relationshipsByPart[normPart]?.removeAll { $0.type.hasSuffix("/hyperlink") }
            var linkAddrs: [CellAddress] = []
            for (addr, cell) in effectiveCells where cell.hyperlink != nil && !(cell.hyperlink?.isEmpty ?? true) {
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
                    linkNodes.append(SwiftOfficeCore.XMLElement("hyperlink", [("ref", addr.description), ("location", target)]))
                }
            }
            root.replaceOrderedChild(
                "hyperlinks",
                with: linkNodes.isEmpty ? nil : SwiftOfficeCore.XMLElement("hyperlinks", elements: linkNodes),
                order: wsOrder
            )
        }

        // 10. pageMargins & pageSetup
        if original?.pageSetup != pageSetup {
            if let ps = pageSetup {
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
            } else {
                root.replaceOrderedChild("pageMargins", with: nil, order: wsOrder)
                root.replaceOrderedChild("pageSetup", with: nil, order: wsOrder)
            }
        }

        // 11. drawings (pictures & charts)
        let drawingsModified: Bool = {
            if drawings.contains(where: \.isAuthored) { return true }
            guard let orig = original else { return !drawings.isEmpty }
            return orig.drawings != drawings
        }()
        if drawingsModified {
            let oldDrawingParts = (package.relationshipsByPart[normPart] ?? [])
                .filter { !$0.isExternal && $0.type.hasSuffix("/drawing") }
                .map { OPCPackage.resolveTarget($0.target, relativeTo: part) }
            package.relationshipsByPart[normPart]?.removeAll { $0.type.hasSuffix("/drawing") }
            for oldDP in oldDrawingParts {
                Workbook.purgePart(oldDP, from: &package)
            }
            if drawings.isEmpty {
                root.replaceOrderedChild("drawing", with: nil, order: wsOrder)
            } else {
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
        }

        // 12. comments + VML legacyDrawing
        if original?.comments != comments {
            let oldCommentParts = (package.relationshipsByPart[normPart] ?? [])
                .filter { !$0.isExternal && ($0.type.hasSuffix("/comments") || $0.type.hasSuffix("/vmlDrawing")) }
                .map { OPCPackage.resolveTarget($0.target, relativeTo: part) }
            package.relationshipsByPart[normPart]?.removeAll {
                $0.type.hasSuffix("/comments") || $0.type.hasSuffix("/vmlDrawing")
            }
            for oldCP in oldCommentParts {
                Workbook.purgePart(oldCP, from: &package)
            }
            if comments.isEmpty {
                root.replaceOrderedChild("legacyDrawing", with: nil, order: wsOrder)
            } else {
                while package.hasPart("/xl/comments\(nextCommentsID).xml") { nextCommentsID += 1 }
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
                root.replaceOrderedChild(
                    "legacyDrawing",
                    with: SwiftOfficeCore.XMLElement("legacyDrawing", [("r:id", vmlRid)]),
                    order: wsOrder
                )
            }
        }

        // 13. tables (tableParts)
        if original?.tables != tables {
            let oldTableParts = (package.relationshipsByPart[normPart] ?? [])
                .filter { !$0.isExternal && $0.type.hasSuffix("/table") }
                .map { OPCPackage.resolveTarget($0.target, relativeTo: part) }
            package.relationshipsByPart[normPart]?.removeAll { $0.type.hasSuffix("/table") }
            for oldTP in oldTableParts {
                Workbook.purgePart(oldTP, from: &package)
            }
            if tables.isEmpty {
                root.replaceOrderedChild("tableParts", with: nil, order: wsOrder)
            } else {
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
                    let normRange = table.range.normalized
                    let colNames = tIdx < resolvedTableColumnNames.count ? resolvedTableColumnNames[tIdx] : []
                    let colElements: [SwiftOfficeCore.XMLElement] = (0..<normRange.columnCount).map { cIdx in
                        let colName = cIdx < colNames.count ? colNames[cIdx] : "Column\(cIdx + 1)"
                        return SwiftOfficeCore.XMLElement("tableColumn", [("id", String(cIdx + 1)), ("name", colName)])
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
                    let tableDoc = SwiftOfficeCore.XMLDocument(
                        root: SwiftOfficeCore.XMLElement("table", tableAttrs, elements: tableChildren)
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
                    with: SwiftOfficeCore.XMLElement("tableParts", [("count", String(tpElements.count))], elements: tpElements),
                    order: wsOrder
                )
            }
        }

        // 14. sparklineGroups (x14:sparklineGroups inside extLst)
        if original?.sparklineGroups != sparklineGroups {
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

        return root
    }

    private func buildDataValidationsElement() -> SwiftOfficeCore.XMLElement? {
        guard !dataValidations.isEmpty else { return nil }
        var dvNodes: [SwiftOfficeCore.XMLElement] = []
        for dv in dataValidations where !dv.ranges.isEmpty {
            let sqref = SpreadsheetXML.formatSqref(dv.ranges)
            guard !sqref.isEmpty else { continue }
            var attrs: [(String, String)] = []
            if dv.type != .none { attrs.append(("type", dv.type.rawValue)) }
            if dv.errorStyle != .stop { attrs.append(("errorStyle", dv.errorStyle.rawValue)) }
            if let op = dv.operator, op != .between { attrs.append(("operator", op.rawValue)) }
            if dv.allowBlank { attrs.append(("allowBlank", "1")) }
            if dv.showInputMessage { attrs.append(("showInputMessage", "1")) }
            if dv.showErrorMessage { attrs.append(("showErrorMessage", "1")) }
            if let et = dv.errorTitle, !et.isEmpty { attrs.append(("errorTitle", et)) }
            if let err = dv.error, !err.isEmpty { attrs.append(("error", err)) }
            if let pt = dv.promptTitle, !pt.isEmpty { attrs.append(("promptTitle", pt)) }
            if let pr = dv.prompt, !pr.isEmpty { attrs.append(("prompt", pr)) }
            attrs.append(("sqref", sqref))

            var children: [SwiftOfficeCore.XMLElement] = []
            if let f1 = dv.formula1, !f1.isEmpty {
                let clean1 = f1.hasPrefix("=") ? String(f1.dropFirst()) : f1
                children.append(SwiftOfficeCore.XMLElement("formula1", text: ExcelNameNormalizer.qualifyFormulaForXML(clean1)))
            }
            if let f2 = dv.formula2, !f2.isEmpty {
                let clean2 = f2.hasPrefix("=") ? String(f2.dropFirst()) : f2
                children.append(SwiftOfficeCore.XMLElement("formula2", text: ExcelNameNormalizer.qualifyFormulaForXML(clean2)))
            }
            dvNodes.append(SwiftOfficeCore.XMLElement("dataValidation", attrs, elements: children))
        }
        guard !dvNodes.isEmpty else { return nil }
        return SwiftOfficeCore.XMLElement(
            "dataValidations",
            [("count", String(dvNodes.count))],
            elements: dvNodes
        )
    }

    private func buildConditionalFormattingElements(styles: inout SpreadsheetStyles) throws -> [SwiftOfficeCore.XMLElement] {
        guard !conditionalFormats.isEmpty else { return [] }
        var elements: [SwiftOfficeCore.XMLElement] = []
        for (idx, rule) in conditionalFormats.enumerated() where !rule.ranges.isEmpty {
            let sqref = SpreadsheetXML.formatSqref(rule.ranges)
            guard !sqref.isEmpty else { continue }
            var attrs: [(String, String)] = [
                ("type", rule.type.rawValue),
                ("priority", String(max(1, rule.priority > 0 ? rule.priority : (idx + 1))))
            ]
            if let ruleStyle = rule.style {
                let dxfId = try styles.dxfID(for: ruleStyle)
                attrs.append(("dxfId", String(dxfId)))
            }
            if let op = rule.operator { attrs.append(("operator", op.rawValue)) }
            if let txt = rule.text, !txt.isEmpty { attrs.append(("text", txt)) }
            if let rank = rule.rank { attrs.append(("rank", String(rank))) }
            if rule.percent { attrs.append(("percent", "1")) }
            if rule.bottom { attrs.append(("bottom", "1")) }

            var ruleChildren: [SwiftOfficeCore.XMLElement] = []
            for f in rule.formulas where !f.isEmpty {
                let clean = f.hasPrefix("=") ? String(f.dropFirst()) : f
                ruleChildren.append(SwiftOfficeCore.XMLElement("formula", text: ExcelNameNormalizer.qualifyFormulaForXML(clean)))
            }
            if rule.type == .colorScale && rule.colorScaleColors.count >= 2 {
                let count = min(3, rule.colorScaleColors.count)
                var cfvos: [SwiftOfficeCore.XMLElement] = [
                    SwiftOfficeCore.XMLElement("cfvo", [("type", "min")])
                ]
                if count == 3 {
                    cfvos.append(SwiftOfficeCore.XMLElement("cfvo", [("type", "percentile"), ("val", "50")]))
                }
                cfvos.append(SwiftOfficeCore.XMLElement("cfvo", [("type", "max")]))
                var colors: [SwiftOfficeCore.XMLElement] = []
                for hex in rule.colorScaleColors.prefix(count) {
                    colors.append(SwiftOfficeCore.XMLElement("color", [("rgb", try SpreadsheetStyles.argb(hex))]))
                }
                ruleChildren.append(SwiftOfficeCore.XMLElement("colorScale", elements: cfvos + colors))
            }

            let cfRule = SwiftOfficeCore.XMLElement("cfRule", attrs, elements: ruleChildren)
            elements.append(SwiftOfficeCore.XMLElement("conditionalFormatting", [("sqref", sqref)], elements: [cfRule]))
        }
        return elements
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
            let tAttrs: [(String, String)] = SpreadsheetXML.needsPreserveSpace(item.text)
                ? [("xml:space", "preserve")]
                : []
            let textNode = SwiftOfficeCore.XMLElement("text", elements: [
                SwiftOfficeCore.XMLElement("t", tAttrs, text: escaped)
            ])
            return SwiftOfficeCore.XMLElement(
                "comment",
                [("ref", addr.description), ("authorId", String(aid)), ("shapeId", "0")],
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
            let anchorCol1 = min(CellAddress.maxColumn - 1, col0 + 1)
            let anchorCol2 = min(CellAddress.maxColumn - 1, col0 + 3)
            shapes += """
            <v:shape id="_x0000_s\(shapeID)" type="#_x0000_t202" \
            style="position:absolute;margin-left:59.25pt;margin-top:1.5pt;width:108pt;height:59.25pt;z-index:\(idx + 1);visibility:hidden" \
            fillcolor="#ffffe1" o:insetmode="auto">\
            <v:fill color2="#ffffe1"/><v:shadow on="t" color="black" obscured="t"/>\
            <v:path o:connecttype="none"/><v:textbox style="mso-direction-alt:auto"><div style="text-align:left"/></v:textbox>\
            <x:ClientData ObjectType="Note"><x:MoveWithCells/><x:SizeWithCells/>\
            <x:Anchor>\(anchorCol1), 15, \(row0), 2, \(anchorCol2), 15, \(row0 + 4), 4</x:Anchor>\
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
                while package.hasPart("/xl/media/image\(nextMediaID).\(ext)") { nextMediaID += 1 }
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
                while package.hasPart("/xl/charts/chart\(nextChartID).xml") { nextChartID += 1 }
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
    private static let defaultEmptyStyle = CellStyle()

    func xml(
        _ address: CellAddress,
        styles: inout SpreadsheetStyles,
        sst: inout SharedStringTable,
        epoch1904: Bool,
        previousStyle: String?,
        hasDynamicArray: inout Bool
    ) throws -> SwiftOfficeCore.XMLElement {
        var attrs: [XMLAttribute] = []
        attrs.reserveCapacity(3)
        let addrString = address.description
        attrs.append(XMLAttribute("r", addrString))

        let needsDateStyle: Bool
        if case .date = value {
            needsDateStyle = !SpreadsheetFormat.isDate(style.numberFormat)
        } else {
            needsDateStyle = false
        }
        if let prev = needsDateStyle ? nil : previousStyle {
            if prev != "0" { attrs.append(XMLAttribute("s", prev)) }
        } else if needsDateStyle || style != Self.defaultEmptyStyle {
            let numericID = try styles.id(for: self)
            if numericID != 0 {
                attrs.append(XMLAttribute("s", String(numericID)))
            }
        }

        var children: [XMLChild] = []
        if let rawFormula = formula {
            let expression = rawFormula.hasPrefix("=") ? String(rawFormula.dropFirst()) : rawFormula
            guard !expression.isEmpty, expression.utf16.count <= 8192 else {
                throw SpreadsheetError.invalidCell("Invalid formula at \(addrString)")
            }
            let effectiveSpillRange: CellRange?
            if let spillRange = spillTargetRange, spillRange.rowCount > 1 || spillRange.columnCount > 1 {
                effectiveSpillRange = spillRange
            } else if ExcelNameNormalizer.containsDynamicArrayFunction(expression) {
                effectiveSpillRange = spillTargetRange ?? CellRange(uncheckedStart: address, end: address)
            } else {
                effectiveSpillRange = nil
            }
            let qualified = ExcelNameNormalizer.qualifyFormulaForXML(expression)
            if let spillRange = effectiveSpillRange {
                hasDynamicArray = true
                attrs.append(XMLAttribute("cm", "1"))
                let refStr = "\(spillRange.start):\(spillRange.end)"
                children.append(.element(SwiftOfficeCore.XMLElement(
                    "f",
                    attributes: [XMLAttribute("t", "array"), XMLAttribute("ref", refStr)],
                    children: [.text(qualified)]
                )))
            } else {
                children.append(.element(SwiftOfficeCore.XMLElement("f", children: [.text(qualified)])))
            }
        } else if let spillRange = spillTargetRange, spillRange.rowCount > 1 || spillRange.columnCount > 1 {
            hasDynamicArray = true
            attrs.append(XMLAttribute("cm", "1"))
        }

        switch value {
        case .blank:
            break
        case .text(let text):
            guard text.utf16.count <= 32_767 else { throw SpreadsheetError.invalidCell("Text too long at \(addrString)") }
            let escaped = SpreadsheetXML.escape(text)
            let preserve = SpreadsheetXML.needsPreserveSpace(text)
            if formula == nil && !isSpilledValue {
                let sIdx = sst.intern(escapedText: escaped, preserveSpace: preserve)
                attrs.append(XMLAttribute("t", "s"))
                children.append(.element(SwiftOfficeCore.XMLElement("v", children: [.text(String(sIdx))])))
            } else {
                attrs.append(XMLAttribute("t", "str"))
                let vAttrs: [XMLAttribute] = preserve ? [XMLAttribute("xml:space", "preserve")] : []
                children.append(.element(SwiftOfficeCore.XMLElement("v", attributes: vAttrs, children: [.text(escaped)])))
            }
        case .number(let number):
            guard number.isFinite else { throw SpreadsheetError.invalidCell(addrString) }
            let numStr: String
            if number >= -9_007_199_254_740_992.0,
               number <= 9_007_199_254_740_992.0,
               let intVal = Int64(exactly: number) {
                numStr = String(intVal)
            } else {
                numStr = SpreadsheetFormat.general(number)
            }
            children.append(.element(SwiftOfficeCore.XMLElement("v", children: [.text(numStr)])))
        case .boolean(let flag):
            attrs.append(XMLAttribute("t", "b"))
            children.append(.element(SwiftOfficeCore.XMLElement("v", children: [.text(flag ? "1" : "0")])))
        case .date(let date):
            let serial = SpreadsheetFormat.serial(date, epoch1904: epoch1904)
            guard serial.isFinite else { throw SpreadsheetError.invalidCell(addrString) }
            children.append(.element(SwiftOfficeCore.XMLElement("v", children: [.text(SpreadsheetFormat.general(serial))])))
        case .error(let message):
            let validCode = ExcelError(code: message)?.rawValue ?? "#VALUE!"
            attrs.append(XMLAttribute("t", "e"))
            children.append(.element(SwiftOfficeCore.XMLElement("v", children: [.text(validCode)])))
        }
        return SwiftOfficeCore.XMLElement("c", attributes: attrs, children: children)
    }
}
