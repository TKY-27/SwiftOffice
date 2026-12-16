import Foundation
import SwiftOfficeCore
import SwiftOfficeRender

extension Worksheet {
    func writeWorksheetParts(
        part: String,
        original: Worksheet?,
        root: SwiftOfficeCore.XMLElement?,
        package: inout OPCPackage,
        styles: inout SpreadsheetStyles,
        sst: inout SharedStringTable,
        epoch1904: Bool,
        sameEpoch: Bool,
        limits: SecurityLimits,
        dynamicArrayCellMetaIndex: Int,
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
        let normPart = OPCPackage.normalizePartPath(part)

        let (effectiveCells, resolvedTableColumnNames) = resolveEffectiveCellsAndTableColumns()

        // 1. sheetPr (tabColor) & 2. sheetViews (freezePane)
        try writeSheetTabColor(root: &root, original: original)
        writeSheetFreezePane(root: &root, original: original)

        // 3. sheetData & single-pass dimension computation
        try writeSheetDataAndDimension(
            root: &root,
            original: original,
            effectiveCells: effectiveCells,
            styles: &styles,
            sst: &sst,
            epoch1904: epoch1904,
            sameEpoch: sameEpoch,
            dynamicArrayCellMetaIndex: dynamicArrayCellMetaIndex,
            hasDynamicArray: &hasDynamicArray
        )

        // 4. cols, 5. autoFilter, 6. mergeCells, 7. conditionalFormatting, 8. dataValidations
        try writeColsElement(root: &root, original: original)
        try writeFilterMergesFormattingAndValidations(root: &root, original: original, styles: &styles)

        // 9. hyperlinks & 10. pageMargins / pageSetup
        writeHyperlinksSection(
            part: part,
            normPart: normPart,
            root: &root,
            original: original,
            effectiveCells: effectiveCells,
            package: &package
        )
        writePageMarginsAndSetup(root: &root, original: original)

        // 11. drawings (pictures & charts) & 12. comments + VML legacyDrawing
        try writeDrawingSection(
            part: part,
            normPart: normPart,
            root: &root,
            original: original,
            limits: limits,
            package: &package,
            nextMediaID: &nextMediaID,
            nextChartID: &nextChartID,
            nextDrawingID: &nextDrawingID
        )
        try writeCommentsAndVMLSection(
            part: part,
            normPart: normPart,
            root: &root,
            original: original,
            package: &package,
            nextCommentsID: &nextCommentsID
        )

        // 13. tables (tableParts) & 14. sparklineGroups (extLst)
        try writeTablesSection(
            part: part,
            normPart: normPart,
            root: &root,
            original: original,
            resolvedTableColumnNames: resolvedTableColumnNames,
            package: &package,
            nextTableFileID: &nextTableFileID,
            usedTableNumericIDs: &usedTableNumericIDs,
            usedTableNamesLower: &usedTableNamesLower
        )
        try writeSparklinesSection(root: &root, original: original)

        return root
    }

    private func resolveEffectiveCellsAndTableColumns() -> (
        cells: [CellAddress: Cell],
        tableColumns: [[String]]
    ) {
        guard !tables.isEmpty else { return (cells, []) }
        var effectiveCells = cells
        var resolvedTableColumnNames: [[String]] = []
        for table in tables {
            let normRange = table.range.normalized
            let colCount = normRange.columnCount
            var usedColNamesLower = Set<String>()
            var names: [String] = []
            names.reserveCapacity(colCount)
            for cIdx in 0..<colCount {
                let headerAddr = CellAddress(
                    uncheckedRow: normRange.start.row,
                    column: normRange.start.column + cIdx
                )
                let candidate = Self.resolveTableColumnCandidate(
                    table: table,
                    columnIndex: cIdx,
                    headerCell: effectiveCells[headerAddr]
                )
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
        return (effectiveCells, resolvedTableColumnNames)
    }

    private static func resolveTableColumnCandidate(
        table: SpreadsheetTable,
        columnIndex: Int,
        headerCell: Cell?
    ) -> String {
        if columnIndex < table.columnNames.count,
           !table.columnNames[columnIndex].trimmingCharacters(in: .whitespaces).isEmpty {
            return table.columnNames[columnIndex]
        }
        if table.hasHeaderRow,
           case .text(let cellText)? = headerCell?.value,
           !cellText.trimmingCharacters(in: .whitespaces).isEmpty {
            return cellText
        }
        return "Column\(columnIndex + 1)"
    }

    private struct SheetRowWriteState {
        let original: Worksheet?
        let effectiveCells: [CellAddress: Cell]
        let epoch1904: Bool
        let sameEpoch: Bool
        let dynamicArrayCellMetaIndex: Int
        let cmTargetString: String
        let hasRowHeights: Bool
        let hasHiddenRows: Bool
    }

    private func writeSheetDataAndDimension(
        root: inout SwiftOfficeCore.XMLElement,
        original: Worksheet?,
        effectiveCells: [CellAddress: Cell],
        styles: inout SpreadsheetStyles,
        sst: inout SharedStringTable,
        epoch1904: Bool,
        sameEpoch: Bool,
        dynamicArrayCellMetaIndex: Int,
        hasDynamicArray: inout Bool
    ) throws {
        let wsOrder = SpreadsheetSchemaOrder.worksheet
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
            rowBuckets[r] != nil || rowHeights[r] != nil || hiddenRows.contains(r)
                || (oldRows[r]?[attribute: "s"] != nil)
        }
        var allRowIndices = Set(rowBuckets.keys)
        allRowIndices.formUnion(retainedOldRows)
        allRowIndices.formUnion(rowHeights.keys)
        allRowIndices.formUnion(hiddenRows)

        let isFreshSheet = original == nil && oldRows.isEmpty
        let state = SheetRowWriteState(
            original: original,
            effectiveCells: effectiveCells,
            epoch1904: epoch1904,
            sameEpoch: sameEpoch,
            dynamicArrayCellMetaIndex: dynamicArrayCellMetaIndex,
            cmTargetString: String(dynamicArrayCellMetaIndex),
            hasRowHeights: !rowHeights.isEmpty,
            hasHiddenRows: !hiddenRows.isEmpty
        )

        var rows = [SwiftOfficeCore.XMLElement]()
        rows.reserveCapacity(allRowIndices.count)
        for index in allRowIndices.sorted() {
            guard (1...CellAddress.maxRow).contains(index) else {
                throw SpreadsheetError.invalidAddress(String(index))
            }
            let rowEl: SwiftOfficeCore.XMLElement
            if isFreshSheet {
                rowEl = try buildFreshRowElement(
                    index: index,
                    rowAddrs: rowBuckets[index],
                    state: state,
                    styles: &styles,
                    sst: &sst,
                    hasDynamicArray: &hasDynamicArray
                )
            } else {
                rowEl = try buildMergedRowElement(
                    index: index,
                    oldRow: oldRows[index],
                    rowAddrs: rowBuckets[index],
                    state: state,
                    styles: &styles,
                    sst: &sst,
                    hasDynamicArray: &hasDynamicArray
                )
            }
            rows.append(rowEl)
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
    }

    private func buildFreshRowElement(
        index: Int,
        rowAddrs: [CellAddress]?,
        state: SheetRowWriteState,
        styles: inout SpreadsheetStyles,
        sst: inout SharedStringTable,
        hasDynamicArray: inout Bool
    ) throws -> SwiftOfficeCore.XMLElement {
        var rowAttrs: [XMLAttribute] = [XMLAttribute("r", String(index))]
        if state.hasHiddenRows && hiddenRows.contains(index) {
            rowAttrs.append(XMLAttribute("hidden", "1"))
        }
        if state.hasRowHeights, let height = rowHeights[index] {
            guard (0...409.5).contains(height) else {
                throw SpreadsheetError.invalidCell("Invalid row height")
            }
            rowAttrs.append(XMLAttribute("ht", String(height)))
            rowAttrs.append(XMLAttribute("customHeight", "1"))
        }
        var rowChildren: [XMLChild] = []
        if var sortedAddrs = rowAddrs {
            if sortedAddrs.count > 1 { sortedAddrs.sort() }
            rowChildren.reserveCapacity(sortedAddrs.count)
            for address in sortedAddrs {
                guard let cell = state.effectiveCells[address] else { continue }
                let cellNode = try cell.xml(
                    address,
                    styles: &styles,
                    sst: &sst,
                    epoch1904: state.epoch1904,
                    previousStyle: nil,
                    dynamicArrayCellMetaIndex: state.dynamicArrayCellMetaIndex,
                    hasDynamicArray: &hasDynamicArray
                )
                rowChildren.append(.element(cellNode))
            }
        }
        return SwiftOfficeCore.XMLElement("row", attributes: rowAttrs, children: rowChildren)
    }

    private func buildMergedRowElement(
        index: Int,
        oldRow: SwiftOfficeCore.XMLElement?,
        rowAddrs: [CellAddress]?,
        state: SheetRowWriteState,
        styles: inout SpreadsheetStyles,
        sst: inout SharedStringTable,
        hasDynamicArray: inout Bool
    ) throws -> SwiftOfficeCore.XMLElement {
        var row = oldRow ?? SwiftOfficeCore.XMLElement("row")
        row[attribute: "r"] = String(index)
        row[attribute: "spans"] = nil
        row[attribute: "hidden"] = (state.hasHiddenRows && hiddenRows.contains(index)) ? "1" : nil
        if state.hasRowHeights, let height = rowHeights[index] {
            guard (0...409.5).contains(height) else {
                throw SpreadsheetError.invalidCell("Invalid row height")
            }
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
        if var sortedAddrs = rowAddrs {
            sortedAddrs.sort()
            for address in sortedAddrs {
                guard let cell = state.effectiveCells[address] else { continue }
                let old = state.original?.cells[address]
                if var node = oldCells[address],
                   old == cell,
                   old?.isSpilledValue == cell.isSpilledValue,
                   old?.spillTargetRange == cell.spillTargetRange,
                   old?.legacyArrayRange == cell.legacyArrayRange,
                   old?.richTextSI == cell.richTextSI,
                   state.sameEpoch,
                   node.firstChild(localName: "f")?[attribute: "t"] != "shared",
                   Self.retainAndRemapSharedStringIndexIfNeeded(&node, sst: &sst) {
                    node[attribute: "r"] = address.description
                    if cell.spillTargetRange != nil {
                        hasDynamicArray = true
                    }
                    row.append(node)
                } else {
                    let oldStyle = old?.style == cell.style && old?.style.sourceProvenance?.xfIndex == cell.style.sourceProvenance?.xfIndex
                        ? oldCells[address]?[attribute: "s"]
                        : nil
                    let cellNode = try cell.xml(
                        address,
                        styles: &styles,
                        sst: &sst,
                        epoch1904: state.epoch1904,
                        previousStyle: oldStyle,
                        dynamicArrayCellMetaIndex: state.dynamicArrayCellMetaIndex,
                        hasDynamicArray: &hasDynamicArray
                    )
                    row.append(cellNode)
                }
            }
        }
        for node in extra { row.append(node) }
        return row
    }

    private static func retainAndRemapSharedStringIndexIfNeeded(
        _ cellNode: inout SwiftOfficeCore.XMLElement,
        sst: inout SharedStringTable
    ) -> Bool {
        guard cellNode[attribute: "t"] == "s" else { return true }
        let rawText = cellNode.firstChild(localName: "v")?.textContent
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let oldIndex = rawText.flatMap(Int.init),
              let newIndex = sst.retainExistingReference(at: oldIndex) else {
            return false
        }
        if newIndex != oldIndex {
            for idx in cellNode.children.indices {
                if case .element(var child) = cellNode.children[idx], child.localName == "v" {
                    child.children = [.text(String(newIndex))]
                    cellNode.children[idx] = .element(child)
                    break
                }
            }
        }
        return true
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
        dynamicArrayCellMetaIndex: Int,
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
        } else if needsDateStyle || style.sourceProvenance != nil || style != Self.defaultEmptyStyle {
            let numericID = try styles.id(for: self)
            if numericID != 0 {
                attrs.append(XMLAttribute("s", String(numericID)))
            }
        }

        var children: [XMLChild] = []
        try appendFormulaMetadataAndElement(
            address: address,
            addrString: addrString,
            cmString: String(dynamicArrayCellMetaIndex),
            attrs: &attrs,
            children: &children,
            hasDynamicArray: &hasDynamicArray
        )
        try appendValueElement(
            addrString: addrString,
            epoch1904: epoch1904,
            sst: &sst,
            attrs: &attrs,
            children: &children
        )
        return SwiftOfficeCore.XMLElement("c", attributes: attrs, children: children)
    }

    private func appendFormulaMetadataAndElement(
        address: CellAddress,
        addrString: String,
        cmString: String,
        attrs: inout [XMLAttribute],
        children: inout [XMLChild],
        hasDynamicArray: inout Bool
    ) throws {
        if let rawFormula = formula {
            let expression = rawFormula.hasPrefix("=") ? String(rawFormula.dropFirst()) : rawFormula
            guard !expression.isEmpty, expression.utf16.count <= 8192 else {
                throw SpreadsheetError.invalidCell("Invalid formula at \(addrString)")
            }
            let qualified = ExcelNameNormalizer.qualifyFormulaForXML(expression)
            let isDynamicFn = ExcelNameNormalizer.containsDynamicArrayFunction(expression)
            if let legacyRange = legacyArrayRange, spillTargetRange == nil, !isDynamicFn {
                let norm = legacyRange.normalized
                let refStr = norm.start == norm.end ? norm.start.description : "\(norm.start):\(norm.end)"
                let fAttrs = [XMLAttribute("t", "array"), XMLAttribute("ref", refStr)]
                children.append(.element(SwiftOfficeCore.XMLElement(
                    "f", attributes: fAttrs, children: [.text(qualified)]
                )))
                return
            }
            let effectiveSpillRange: CellRange?
            if let spillRange = spillTargetRange {
                effectiveSpillRange = spillRange
            } else if isDynamicFn {
                effectiveSpillRange = CellRange(uncheckedStart: address, end: address)
            } else {
                effectiveSpillRange = nil
            }
            if let spillRange = effectiveSpillRange {
                hasDynamicArray = true
                attrs.append(XMLAttribute("cm", cmString))
                let refStr = "\(spillRange.start):\(spillRange.end)"
                let fAttrs = [XMLAttribute("t", "array"), XMLAttribute("ref", refStr)]
                children.append(.element(SwiftOfficeCore.XMLElement(
                    "f", attributes: fAttrs, children: [.text(qualified)]
                )))
            } else {
                children.append(.element(SwiftOfficeCore.XMLElement("f", children: [.text(qualified)])))
            }
        } else if let spillRange = spillTargetRange, spillRange.rowCount > 1 || spillRange.columnCount > 1 {
            hasDynamicArray = true
            attrs.append(XMLAttribute("cm", cmString))
        }
    }

    private func appendValueElement(
        addrString: String,
        epoch1904: Bool,
        sst: inout SharedStringTable,
        attrs: inout [XMLAttribute],
        children: inout [XMLChild]
    ) throws {
        switch value {
        case .blank:
            break
        case .text(let text):
            guard text.utf16.count <= 32_767 else {
                throw SpreadsheetError.invalidCell("Text too long at \(addrString)")
            }
            let escaped = SpreadsheetXML.escape(text)
            let preserve = SpreadsheetXML.needsPreserveSpace(text)
            if formula == nil && !isSpilledValue {
                let sIdx: Int
                if let richSI = richTextSI, SpreadsheetXML.richString(richSI) == text {
                    sIdx = sst.internRichSI(richSI)
                } else {
                    let escapedPh = phoneticText.map(SpreadsheetXML.escape)
                    sIdx = sst.intern(
                        escapedText: escaped,
                        preserveSpace: preserve,
                        escapedPhonetic: escapedPh,
                        baseUTF16Count: text.utf16.count
                    )
                }
                attrs.append(XMLAttribute("t", "s"))
                children.append(.element(SwiftOfficeCore.XMLElement("v", children: [.text(String(sIdx))])))
            } else {
                attrs.append(XMLAttribute("t", "str"))
                children.append(.element(SwiftOfficeCore.XMLElement("v", children: [.text(escaped)])))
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
            let serialStr = SpreadsheetFormat.general(serial)
            children.append(.element(SwiftOfficeCore.XMLElement("v", children: [.text(serialStr)])))
        case .error(let message):
            let validCode = ExcelError(code: message)?.rawValue ?? "#VALUE!"
            attrs.append(XMLAttribute("t", "e"))
            children.append(.element(SwiftOfficeCore.XMLElement("v", children: [.text(validCode)])))
        }
    }
}
