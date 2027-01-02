import Foundation
import SwiftOfficeCore
import SwiftOfficeRender

extension Worksheet {
    func writeWorksheetParts(
        part: String,
        original: Worksheet?, reserved: SpreadsheetPartPaths,
        package: inout OPCPackage,
        styles: inout SpreadsheetStyles,
        sst: inout SharedStringTable,
        epoch1904: Bool,
        sameEpoch: Bool,
        externalLinks: Int,
        limits: SecurityLimits,
        dynamicArrayCellMetaIndex: Int,
        richErrors: RichErrorWriter,
        nextTableFileID: inout Int,
        usedTableNumericIDs: inout Set<Int>,
        usedTableNamesLower: inout Set<String>,
        nextMediaID: inout Int,
        nextChartID: inout Int,
        nextDrawingID: inout Int,
        nextCommentsID: inout Int,
        formulas: DynamicFormulas,
        hasDynamicArray: inout Bool
    ) throws -> ZIPEntryPayload {
        try checkArrayParts()
        let normPart = OPCPackage.normalizePartPath(part)
        var effectiveCells = cells
        // Some imported query tables have names in the definition but empty header cells.
        for table in tables where table.hasHeaderRow { table.syncHeaders(in: &effectiveCells) }
        effectiveCells = withDynamicFormulas(effectiveCells, formulas: formulas)
        let plan = try prepareSheetRowPlan(effectiveCells: effectiveCells)

        func applyPostSheetData(_ root: inout SwiftOfficeCore.XMLElement) throws {
            try writeFilterMergesFormattingAndValidations(
                root: &root, part: normPart, original: original, styles: &styles, package: &package
            )
            writeHyperlinksSection(
                part: part, normPart: normPart, root: &root, original: original,
                effectiveCells: effectiveCells, package: &package
            )
            try writeDrawingSection(
                reserved: reserved, part: part, normPart: normPart, root: &root, original: original, limits: limits,
                package: &package, nextMediaID: &nextMediaID, nextChartID: &nextChartID, nextDrawingID: &nextDrawingID
            )
            try writeCommentsAndVMLSection(
                reserved: reserved, part: part, normPart: normPart, root: &root, original: original, limits: limits,
                package: &package, nextCommentsID: &nextCommentsID
            )
            try writeTablesSection(
                reserved: reserved, part: part, normPart: normPart, root: &root, original: original, package: &package,
                nextTableFileID: &nextTableFileID, usedTableNumericIDs: &usedTableNumericIDs,
                usedTableNamesLower: &usedTableNamesLower
            )
            try writeSparklinesSection(root: &root, original: original)
        }

        if original == nil && !plan.rows.isEmpty {
            let marker = UUID().uuidString
            var root = SwiftOfficeCore.XMLElement("worksheet")
            try applyPreSheetData(&root, original: nil, end: plan.end, marker: marker, styles: &styles)
            let preXML = try XMLWriter.serialize(SwiftOfficeCore.XMLDocument(root: root))
            guard let preSlot = preXML.range(of: Data(marker.utf8)) else {
                throw OfficeError.invalidWorkbook("Missing sheetData in worksheet")
            }
            let slice = try Compression.deflateStream(maxCompressionRatio: limits.maxCompressionRatio) { write in
                var chunk = [UInt8]()
                chunk.reserveCapacity(65_536)
                func flush() throws {
                    guard !chunk.isEmpty else { return }
                    // chunk.withUnsafeBytes passes a valid buffer covering exactly chunk.count bytes.
                    try chunk.withUnsafeBytes(write)
                    chunk.removeAll(keepingCapacity: true)
                }
                chunk.append(contentsOf: preXML[..<preSlot.lowerBound])
                _ = try writeSheetRows(
                    package: package, part: part, limits: limits, original: nil, effectiveCells: effectiveCells,
                    plan: plan, styles: &styles, sst: &sst, epoch1904: epoch1904, sameEpoch: sameEpoch,
                    externalLinks: externalLinks, dynamicArrayCellMetaIndex: dynamicArrayCellMetaIndex,
                    richErrors: richErrors, hasDynamicArray: &hasDynamicArray
                ) { rowXML in
                    chunk.append(contentsOf: rowXML.utf8)
                    if chunk.count >= 65_536 { try flush() }
                }
                try applyPostSheetData(&root)
                let postXML = try XMLWriter.serialize(SwiftOfficeCore.XMLDocument(root: root))
                guard let postSlot = postXML.range(of: Data(marker.utf8)) else {
                    throw OfficeError.invalidWorkbook("Missing sheetData in worksheet")
                }
                chunk.append(contentsOf: postXML[postSlot.upperBound...])
                try flush()
            }
            return .compressed(slice)
        }

        var rows = Data()
        rows.reserveCapacity(min(effectiveCells.count, 2_000_000) * 32)
        let sourceRoot = try writeSheetRows(
            package: package, part: part, limits: limits, original: original, effectiveCells: effectiveCells,
            plan: plan, styles: &styles, sst: &sst, epoch1904: epoch1904, sameEpoch: sameEpoch,
            externalLinks: externalLinks, dynamicArrayCellMetaIndex: dynamicArrayCellMetaIndex,
            richErrors: richErrors, hasDynamicArray: &hasDynamicArray
        ) { rows.append(contentsOf: $0.utf8) }
        var root = sourceRoot ?? SwiftOfficeCore.XMLElement("worksheet")
        // A vendor extension can contain a nested <sheetData/>. Only splice into our own slot.
        let marker = rows.isEmpty ? "" : UUID().uuidString
        try applyPreSheetData(&root, original: original, end: plan.end, marker: marker, styles: &styles)
        try applyPostSheetData(&root)

        let xml = try XMLWriter.serialize(SwiftOfficeCore.XMLDocument(root: root))
        if !rows.isEmpty {
            guard let slot = xml.range(of: Data(marker.utf8)) else {
                throw OfficeError.invalidWorkbook("Missing sheetData in worksheet")
            }
            rows.insert(contentsOf: xml[..<slot.lowerBound], at: rows.startIndex)
            rows.append(xml[slot.upperBound...])
            return .uncompressed(rows)
        }
        return .uncompressed(xml)
    }

    private func applyPreSheetData(
        _ root: inout SwiftOfficeCore.XMLElement,
        original: Worksheet?,
        end: CellAddress,
        marker: String,
        styles: inout SpreadsheetStyles
    ) throws {
        if root[attribute: "xmlns"] == nil { root[attribute: "xmlns"] = SpreadsheetXML.namespace }
        if root[attribute: "xmlns:r"] == nil { root[attribute: "xmlns:r"] = OPCNamespaces.relationships }
        try writeSheetTabColor(root: &root, original: original)
        writeSheetFreezePane(root: &root, original: original)
        var data = root.firstChild(localName: "sheetData") ?? SwiftOfficeCore.XMLElement("sheetData")
        if !marker.isEmpty { data.children.insert(.text(marker), at: 0) }
        root.replaceOrderedChild("sheetData", with: data, order: SpreadsheetSchemaOrder.worksheet)
        root.replaceOrderedChild(
            "dimension",
            with: SwiftOfficeCore.XMLElement("dimension", [("ref", "A1:\(end)")]),
            order: SpreadsheetSchemaOrder.worksheet
        )
        try writeColsElement(root: &root, original: original, styles: &styles)
        writePageMarginsAndSetup(root: &root, original: original)
    }

    private struct SheetRowPlan {
        let sortedAddrs: [CellAddress]
        let rows: [(row: Int, range: Range<Int>)]
        let end: CellAddress
    }

    private func prepareSheetRowPlan(effectiveCells: [CellAddress: Cell]) throws -> SheetRowPlan {
        var sortedAddrs = Array(effectiveCells.keys)
        sortedAddrs.sort()
        var rowMax = sortedAddrs.last?.row ?? 1
        var colMax = 1
        for addr in sortedAddrs where addr.column > colMax { colMax = addr.column }
        for merge in mergedRanges {
            let norm = merge.normalized
            if norm.end.row > rowMax { rowMax = norm.end.row }
            if norm.end.column > colMax { colMax = norm.end.column }
        }
        let extraRows: [Int] = (rowHeights.isEmpty && hiddenRows.isEmpty)
            ? []
            : Set(rowHeights.keys).union(hiddenRows).sorted()

        var rows: [(row: Int, range: Range<Int>)] = []
        rows.reserveCapacity(min(sortedAddrs.count, rowMax) + extraRows.count)
        var addrIdx = 0
        var extraIdx = 0
        while addrIdx < sortedAddrs.count || extraIdx < extraRows.count {
            let nextAddrRow = addrIdx < sortedAddrs.count ? sortedAddrs[addrIdx].row : Int.max
            let nextExtraRow = extraIdx < extraRows.count ? extraRows[extraIdx] : Int.max
            if nextAddrRow <= nextExtraRow {
                let start = addrIdx
                while addrIdx < sortedAddrs.count && sortedAddrs[addrIdx].row == nextAddrRow { addrIdx += 1 }
                rows.append((nextAddrRow, start..<addrIdx))
                if nextAddrRow == nextExtraRow { extraIdx += 1 }
            } else {
                rows.append((nextExtraRow, 0..<0))
                extraIdx += 1
            }
        }
        return SheetRowPlan(sortedAddrs: sortedAddrs, rows: rows, end: try CellAddress(row: rowMax, column: colMax))
    }

    private struct SheetRowWriteState {
        let original: Worksheet?
        let effectiveCells: [CellAddress: Cell]
        let epoch1904: Bool
        let sameEpoch: Bool
        let dynamicArrayCellMetaIndex: Int
        let richErrors: RichErrorWriter
        let hasRowHeights: Bool
        let hasHiddenRows: Bool
        /// `si` of shared-formula groups whose master `<c>` is written verbatim, so members may be too.
        let retainedSharedFormulaGroups: Set<String>
        let externalLinks: Int
    }

    private static func isUnchanged(_ cell: Cell, from old: Cell?, sameEpoch: Bool) -> Bool {
        sameEpoch && cell.isUnchanged(from: old)
    }

    /// A shared-formula member is kept verbatim only while its group's master is kept verbatim too.
    private static func canRetainFormulaNode(_ node: SwiftOfficeCore.XMLElement, groups: Set<String>) -> Bool {
        guard let formula = node.firstChild(localName: "f"), formula[attribute: "t"] == "shared" else { return true }
        return formula[attribute: "si"].map(groups.contains) ?? false
    }

    private func writeSheetRows(
        package: OPCPackage,
        part: String,
        limits: SecurityLimits,
        original: Worksheet?,
        effectiveCells: [CellAddress: Cell],
        plan: SheetRowPlan,
        styles: inout SpreadsheetStyles,
        sst: inout SharedStringTable,
        epoch1904: Bool,
        sameEpoch: Bool,
        externalLinks: Int,
        dynamicArrayCellMetaIndex: Int,
        richErrors: RichErrorWriter,
        hasDynamicArray: inout Bool,
        emitRow: (String) throws -> Void
    ) throws -> SwiftOfficeCore.XMLElement? {
        let sortedAddrs = plan.sortedAddrs
        let modelRows = plan.rows
        var retainedGroups = Set<String>()
        if let original {
            for (address, group) in original.sourceSharedMasters.values.joined() {
                let old = original.cells[address]
                if let cell = effectiveCells[address]?.looking(like: old), Self.isUnchanged(cell, from: old, sameEpoch: sameEpoch) {
                    retainedGroups.insert(group)
                }
            }
        }
        let state = SheetRowWriteState(
            original: original,
            effectiveCells: effectiveCells,
            epoch1904: epoch1904,
            sameEpoch: sameEpoch,
            dynamicArrayCellMetaIndex: dynamicArrayCellMetaIndex,
            richErrors: richErrors,
            hasRowHeights: !rowHeights.isEmpty,
            hasHiddenRows: !hiddenRows.isEmpty,
            retainedSharedFormulaGroups: retainedGroups,
            externalLinks: externalLinks
        )
        func emit(_ index: Int, range: Range<Int>, oldRow: SwiftOfficeCore.XMLElement?) throws {
            guard (1...CellAddress.maxRow).contains(index) else {
                throw OfficeError.invalidAddress(String(index))
            }
            let rowAddrs = sortedAddrs[range]
            let xml: String
            if original == nil {
                xml = try freshRowXML(
                    index: index,
                    rowAddrs: rowAddrs,
                    state: state,
                    styles: &styles,
                    sst: &sst,
                    hasDynamicArray: &hasDynamicArray
                )
            } else {
                let rowEl = try buildMergedRowElement(
                    index: index,
                    oldRow: oldRow,
                    rowAddrs: rowAddrs,
                    state: state,
                    styles: &styles,
                    sst: &sst,
                    hasDynamicArray: &hasDynamicArray
                )
                xml = try XMLWriter.serializeElement(rowEl)
            }
            try emitRow(xml)
        }
        var next = 0
        func merge(_ index: Int, _ row: SwiftOfficeCore.XMLElement) throws {
            while next < modelRows.count, modelRows[next].row < index {
                try emit(modelRows[next].row, range: modelRows[next].range, oldRow: nil)
                next += 1
            }
            if next < modelRows.count, modelRows[next].row == index {
                try emit(index, range: modelRows[next].range, oldRow: row)
                next += 1
            } else if row[attribute: "s"] != nil || row[attribute: "outlineLevel"] != nil || row[attribute: "collapsed"] != nil
                        || row.elementChildren.contains(where: { $0.localName != "c" }) {
                try emit(index, range: 0..<0, oldRow: row)
            }
        }
        guard let original else {
            for entry in modelRows { try emit(entry.row, range: entry.range, oldRow: nil) }
            return nil
        }
        var previous = 0
        var unordered: [Int: SwiftOfficeCore.XMLElement] = [:]
        let root = try SpreadsheetXML.streamPart(package, part, limits, element: "row", in: ["worksheet", "sheetData"]) { row in
            previous = row[attribute: "r"].flatMap(Int.init) ?? previous + 1
            if !original.sourceRowsAscending {
                unordered[previous] = row
            } else {
                try merge(previous, row)
            }
        }
        for (index, row) in unordered.sorted(by: { $0.key < $1.key }) { try merge(index, row) }
        for entry in modelRows[next...] { try emit(entry.row, range: entry.range, oldRow: nil) }
        return root
    }

    private func freshRowXML(
        index: Int,
        rowAddrs: ArraySlice<CellAddress>,
        state: SheetRowWriteState,
        styles: inout SpreadsheetStyles,
        sst: inout SharedStringTable,
        hasDynamicArray: inout Bool
    ) throws -> String {
        var xml = "<row r=\"\(index)\""
        if state.hasHiddenRows && hiddenRows.contains(index) { xml += " hidden=\"1\"" }
        if state.hasRowHeights, let height = rowHeights[index] {
            guard (0...409.5).contains(height) else {
                throw OfficeError.invalidCell("Invalid row height")
            }
            xml += " ht=\"\(height)\" customHeight=\"1\""
        }
        guard !rowAddrs.isEmpty else { return xml + "/>" }
        xml.reserveCapacity(rowAddrs.count * 36)
        xml += ">"
        for address in rowAddrs {
            guard let cell = state.effectiveCells[address] else { continue }
            if dataTable(at: address) == nil, let simple = cell.simpleXML(address, sst: &sst) {
                xml += simple
            } else {
                if let formula = cell.formula { try Cell.checkFormula(formula, at: address, externalLinks: state.externalLinks) }
                let node = try cell.xml(
                    address, styles: &styles, sst: &sst, epoch1904: state.epoch1904, previousStyle: nil,
                    dynamicArrayCellMetaIndex: state.dynamicArrayCellMetaIndex, richErrors: state.richErrors,
                    dataTable: dataTable(at: address),
                    hasDynamicArray: &hasDynamicArray
                )
                xml += try XMLWriter.serializeElement(node)
            }
        }
        xml += "</row>"
        return xml
    }

    private func buildMergedRowElement(
        index: Int,
        oldRow: SwiftOfficeCore.XMLElement?,
        rowAddrs: ArraySlice<CellAddress>,
        state: SheetRowWriteState,
        styles: inout SpreadsheetStyles,
        sst: inout SharedStringTable,
        hasDynamicArray: inout Bool
    ) throws -> SwiftOfficeCore.XMLElement {
        var row = oldRow ?? SwiftOfficeCore.XMLElement("row")
        let inherited = try Self.rowStyle(
            row[attribute: "s"], customFormat: row[attribute: "customFormat"], count: styles.styleCount, row: index
        )
        row[attribute: "r"] = String(index)
        row[attribute: "spans"] = nil
        row[attribute: "hidden"] = (state.hasHiddenRows && hiddenRows.contains(index)) ? "1" : nil
        if state.hasRowHeights, let height = rowHeights[index] {
            // An unchanged height keeps its own flag, so automatically sized rows stay automatic.
            if state.original?.rowHeights[index] != height || oldRow == nil {
                guard (0...409.5).contains(height) else {
                    throw OfficeError.invalidCell("Invalid row height")
                }
                row[attribute: "ht"] = String(height)
                row[attribute: "customHeight"] = "1"
            }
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
        if !rowAddrs.isEmpty {
            for address in rowAddrs {
                guard let cell = state.effectiveCells[address] else { continue }
                let old = state.original?.cells[address]
                let sameContent = Self.isUnchanged(cell.looking(like: old), from: old, sameEpoch: state.sameEpoch)
                if var node = oldCells[address], sameContent,
                   Self.canRetainFormulaNode(node, groups: state.retainedSharedFormulaGroups),
                   Self.retainAndRemapSharedStringIndexIfNeeded(&node, sst: &sst) {
                    node[attribute: "r"] = address.description
                    // Everything else that the file says about the cell stays, such as its data table or rich value.
                    if let old, !cell.style.hasSameSourceStyle(as: old.style) {
                        node[attribute: "s"] = try cell.styleReference(styles: &styles, previous: nil) ?? (inherited == 0 ? nil : "0")
                    }
                    if cell.spillTargetRange != nil {
                        hasDynamicArray = true
                    }
                    row.append(node)
                } else {
                    let oldStyle = old.map { cell.style.hasSameSourceStyle(as: $0.style) } == true
                        ? oldCells[address]?[attribute: "s"]
                        : nil
                    if let formula = cell.formula, formula != old?.formula {
                        try Cell.checkFormula(formula, at: address, externalLinks: state.externalLinks)
                    }
                    var cellNode = try cell.xml(
                        address,
                        styles: &styles,
                        sst: &sst,
                        epoch1904: state.epoch1904,
                        previousStyle: oldStyle,
                        dynamicArrayCellMetaIndex: state.dynamicArrayCellMetaIndex, richErrors: state.richErrors,
                        dataTable: dataTable(at: address),
                        hasDynamicArray: &hasDynamicArray
                    )
                    if inherited != 0, cellNode[attribute: "s"] == nil { cellNode[attribute: "s"] = "0" }
                    // The link to a rich value belongs to the value.
                    if sameContent { cellNode[attribute: "vm"] = oldCells[address]?[attribute: "vm"] }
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

extension Cell {
    /// This cell with the style and link of another, which are not part of its content.
    func looking(like other: Cell?) -> Cell {
        guard let other else { return self }
        var result = self
        (result.style, result.hyperlink) = (other.style, other.hyperlink)
        return result
    }

    /// Excel has to repair a file with a formula that it cannot read. Formulas from a file are written as they were.
    static func checkFormula(_ formula: String, at address: some CustomStringConvertible, externalLinks: Int) throws {
        guard formula.utf16.count <= 8192 else { throw OfficeError.invalidCell("The formula in \(address) is too long") }
        guard let problem = formulaProblem(formula, externalLinks: externalLinks) else { return }
        throw OfficeError.invalidContent("The formula '=\(formula)' in \(address) is not valid: \(problem)", code: "XLSX_INVALID_FORMULA")
    }

    /// What is wrong with a formula. The parser does not know every way to write a reference to another workbook, such as
    /// `[1]!Sales[Net]`, or to a DDE server, such as `server|'topic'!item`, so formulas with them are left alone.
    ///
    /// `externalLinks` is how many other workbooks the file knows. It numbers them, and a formula has only the number.
    package static func formulaProblem(_ formula: String, externalLinks: Int? = nil) -> String? {
        // `[0]` is the file itself.
        if let externalLinks, let name = externalWorkbooks(in: formula).first(where: { !(0...externalLinks).contains(Int($0) ?? -1) }) {
            return "The file has no link to the workbook [\(name)]. Keep the value of the cell, or edit the workbook that has the link."
        }
        do {
            return ExcelFormulaLimits.problem(in: try FormulaParser().parse(formula))
        } catch {
            if formula.range(of: #"\[[0-9]+\]|[^\s(,|]\|[^|)]+!"#, options: .regularExpression) != nil { return nil }
            return error.localizedDescription
        }
    }

    /// `1` for `[1]Sheet!A1`, `'[1]My sheet'!A1` and `[1]!Name`, but not for the column in `Table[1]`.
    package static func externalWorkbooks(in formula: String) -> [String] {
        guard formula.utf8.contains(UInt8(ascii: "[")) else { return [] }
        let chars = Array(formula)
        var names: [String] = [], index = 0
        /// The place behind the closing quote. A doubled quote belongs to the text.
        func end(of quote: Character) -> Int {
            var next = index + 1
            while next < chars.count {
                if chars[next] == quote {
                    guard next + 1 < chars.count, chars[next + 1] == quote else { return next + 1 }
                    next += 1
                }
                next += 1
            }
            return next
        }
        func isWord(_ char: Character) -> Bool { char.isLetter || char.isNumber || char == "_" || char == "." }
        while index < chars.count {
            switch chars[index] {
            case "\"":
                index = end(of: "\"")
            case "'":
                let next = end(of: "'")
                if next < chars.count, chars[next] == "!", let first = chars[index..<next].firstIndex(of: "["),
                   let last = chars[first..<next].firstIndex(of: "]") {
                    names.append(String(chars[(first + 1)..<last]))
                }
                index = next
            case "[":
                let isColumn = index > 0 && (isWord(chars[index - 1]) || chars[index - 1] == "]")
                let start = index + 1
                var depth = 0
                // In a structured reference, `'` stands before a bracket of a column name.
                repeat {
                    if chars[index] == "[" { depth += 1 }
                    if chars[index] == "]" { depth -= 1 }
                    index += chars[index] == "'" ? 2 : 1
                } while depth > 0 && index < chars.count
                guard depth == 0, !isColumn else { continue }
                let next = chars[index...].firstIndex { !isWord($0) && $0 != ":" }
                if let next, chars[next] == "!" { names.append(String(chars[start..<(index - 1)])) }
            default:
                index += 1
            }
        }
        return names
    }
}

private extension Cell {
    private static let defaultEmptyStyle = CellStyle()

    /// Only generated addresses, finite numbers and string indices go directly into XML.
    func simpleXML(_ address: CellAddress, sst: inout SharedStringTable) -> String? {
        guard formula == nil, !isSpilledValue, spillTargetRange == nil, style.sharesStorage(with: Self.defaultEmptyStyle) else {
            return nil
        }
        switch value {
        case .number(let number) where number.isFinite:
            return "<c r=\"\(address)\"><v>\(SpreadsheetFormat.losslessXMLNumberString(number))</v></c>"
        case .text(let text) where richTextSI == nil && phoneticText == nil && text.utf16.count <= 32_767:
            let index = sst.intern(escapedText: SpreadsheetXML.escape(text), preserveSpace: SpreadsheetXML.needsPreserveSpace(text))
            return "<c r=\"\(address)\" t=\"s\"><v>\(index)</v></c>"
        default:
            return nil
        }
    }

    func xml(
        _ address: CellAddress,
        styles: inout SpreadsheetStyles,
        sst: inout SharedStringTable,
        epoch1904: Bool,
        previousStyle: String?,
        dynamicArrayCellMetaIndex: Int,
        richErrors: RichErrorWriter,
        dataTable: SwiftOfficeCore.XMLElement? = nil,
        hasDynamicArray: inout Bool
    ) throws -> SwiftOfficeCore.XMLElement {
        var attrs: [XMLAttribute] = []
        attrs.reserveCapacity(3)
        let addrString = address.description
        attrs.append(XMLAttribute("r", addrString))

        if let reference = try styleReference(styles: &styles, previous: previousStyle) {
            attrs.append(XMLAttribute("s", reference))
        }

        if case .error(let error) = value, let index = richErrors.index(for: richError ?? RichError(error: error)) {
            attrs.append(XMLAttribute("vm", index))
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
        if formula == nil, let dataTable { children.append(.element(dataTable)) }
        try appendValueElement(
            addrString: addrString,
            epoch1904: epoch1904,
            sst: &sst,
            attrs: &attrs,
            children: &children
        )
        return SwiftOfficeCore.XMLElement("c", attributes: attrs, children: children)
    }

    /// The value of the attribute `s`; `nil` for the default style.
    func styleReference(styles: inout SpreadsheetStyles, previous: String?) throws -> String? {
        var needsDateStyle = false
        if case .date = value { needsDateStyle = !SpreadsheetFormat.isDate(style.numberFormat) }
        if let previous, !needsDateStyle { return previous }
        guard needsDateStyle || style.sourceProvenance != nil || style != Self.defaultEmptyStyle else { return nil }
        let id = try styles.id(for: self)
        return id == 0 ? nil : String(id)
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
                throw OfficeError.invalidCell("Invalid formula at \(addrString)")
            }
            let qualified = ExcelNameNormalizer.qualifyFormulaForXML(expression)
            if let norm = arrayRange(at: address) {
                let refStr = norm.start == norm.end ? norm.start.description : "\(norm.start):\(norm.end)"
                let fAttrs = [XMLAttribute("t", "array"), XMLAttribute("ref", refStr)]
                children.append(.element(SwiftOfficeCore.XMLElement(
                    "f", attributes: fAttrs, children: [.text(qualified)]
                )))
                return
            }
            if let spillRange = spillTargetRange, spillRange.start == address {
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
                throw OfficeError.invalidCell("Text too long at \(addrString)")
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
            guard number.isFinite else {
                throw OfficeError.invalidContent("The number in \(addrString) is infinite or not a number.", code: "XLSX_INVALID_NUMBER")
            }
            let numStr = SpreadsheetFormat.losslessXMLNumberString(number)
            children.append(.element(SwiftOfficeCore.XMLElement("v", children: [.text(numStr)])))
        case .boolean(let flag):
            attrs.append(XMLAttribute("t", "b"))
            children.append(.element(SwiftOfficeCore.XMLElement("v", children: [.text(flag ? "1" : "0")])))
        case .date(let date):
            // Pivot sources use numeric serials for dates before the workbook's epoch.
            guard let serial = SpreadsheetFormat.validDateSerial(date, epoch1904: epoch1904, allowNegative: true) else {
                throw OfficeError.invalidContent("The date in \(addrString) is outside Excel's range.", code: "XLSX_INVALID_NUMBER")
            }
            // Date -> serial conversion is inexact, so dates keep the 15-digit form instead of float noise.
            let serialStr = SpreadsheetFormat.general(serial)
            children.append(.element(SwiftOfficeCore.XMLElement("v", children: [.text(serialStr)])))
        case .error(let error):
            attrs.append(XMLAttribute("t", "e"))
            children.append(.element(SwiftOfficeCore.XMLElement("v", children: [.text(error.savedValue)])))
        }
    }
}
