import Foundation
import SwiftOfficeCore

extension Worksheet {
    struct WorksheetReadContext {
        let sheetName: String
        let sheetPath: String
        let package: OPCPackage
        let styles: [CellStyle]
        let isDateStyles: [Bool]
        let dxfStyles: [CellStyle]
        let themePalette: [String]
        let strings: [String]
        let phonetics: [Int: String]
        let richSIs: [Int: SwiftOfficeCore.XMLElement]
        let dynamicArrayCMIndices: Set<Int>
        let richErrors: [Int: RichError]
        let epoch1904: Bool
        let limits: SecurityLimits
    }

    /// State carried across the streamed rows of one sheet.
    private struct SheetRowReadState {
        var previousRow = 0
        var sharedFormulas: [Int: (anchor: CellAddress, expression: String)] = [:]
        /// Shared-formula members that appeared before their master.
        var unresolvedMembers: [(address: CellAddress, group: Int)] = []
        var spills = SpillIndex()
        var dataTables: [CellAddress: SwiftOfficeCore.XMLElement] = [:]
        var unorderedCells = false
        /// Cells whose own rich text uses prefixes, with their row and cell. The root is complete only after the last row.
        var prefixedRichText: [(address: CellAddress, ancestors: [SwiftOfficeCore.XMLElement])] = []
    }

    /// A segment tree over Excel's fixed column grid. In row order, only the greatest end row
    /// covering a column matters. Both adding a rectangle and testing a cell take O(log columns).
    struct SpillIndex {
        private var ranges: [CellRange?] = []
        var isEmpty: Bool { ranges.isEmpty }

        mutating func insert(_ range: CellRange) {
            if ranges.isEmpty { ranges = Array(repeating: nil, count: CellAddress.maxColumn * 2) }
            var left = CellAddress.maxColumn + range.start.column - 1
            var right = CellAddress.maxColumn + range.end.column
            while left < right {
                if left & 1 == 1 {
                    if (ranges[left]?.end.row ?? 0) < range.end.row { ranges[left] = range }
                    left += 1
                }
                if right & 1 == 1 {
                    right -= 1
                    if (ranges[right]?.end.row ?? 0) < range.end.row { ranges[right] = range }
                }
                left /= 2
                right /= 2
            }
        }

        func anchor(at address: CellAddress) -> CellAddress? {
            guard !ranges.isEmpty else { return nil }
            var node = CellAddress.maxColumn + address.column - 1
            while node > 0 {
                if let range = ranges[node], range.end.row >= address.row { return range.start }
                node /= 2
            }
            return nil
        }
    }

    /// Returns the sheet and its XML root without the `<row>` elements.
    static func read(
        name: String,
        sheetPath: String,
        package: OPCPackage,
        styles: [CellStyle],
        isDateStyles: [Bool],
        dxfStyles: [CellStyle],
        home: SpreadsheetImport,
        strings: [String],
        phonetics: [Int: String],
        richSIs: [Int: SwiftOfficeCore.XMLElement] = [:],
        dynamicArrayCMIndices: Set<Int> = [],
        richErrors: [Int: RichError] = [:],
        epoch1904: Bool,
        limits: SecurityLimits,
        remaining: inout Int
    ) throws -> (sheet: Worksheet, root: SwiftOfficeCore.XMLElement) {
        let ctx = WorksheetReadContext(
            sheetName: name,
            sheetPath: sheetPath,
            package: package,
            styles: styles,
            isDateStyles: isDateStyles,
            dxfStyles: dxfStyles,
            themePalette: home.theme,
            strings: strings,
            phonetics: phonetics,
            richSIs: richSIs,
            dynamicArrayCMIndices: dynamicArrayCMIndices, richErrors: richErrors,
            epoch1904: epoch1904,
            limits: limits
        )
        var result = Worksheet(name: name)
        guard let sheetData = try package.partData(sheetPath, limits: limits) else {
            throw OfficeError.missingPart(sheetPath)
        }
        // Size from the actual decoded part, never from the untrusted <dimension> or ZIP size.
        let hint = Self.estimateCellCountHint(sheetData, remaining: remaining)
        if hint > 0 { result.cells.reserveCapacity(hint) }
        var rowState = SheetRowReadState()
        let root = try SpreadsheetXML.streamData(
            sheetData, package: package, path: sheetPath, limits: limits,
            element: "row", in: ["worksheet", "sheetData"]
        ) { try readRow($0, context: ctx, state: &rowState, remaining: &remaining, into: &result) }
        guard root.localName == "worksheet", root.firstChild(localName: "sheetData") != nil else {
            throw OfficeError.invalidWorkbook("Expected worksheet and sheetData")
        }
        // Cell-like tags in extensions must not leave uncharged capacity on every sheet.
        if result.cells.count < hint / 2 {
            result.cells = Dictionary(uniqueKeysWithValues: result.cells.lazy.map { ($0.key, $0.value) })
        }
        for (address, ancestors) in rowState.prefixedRichText {
            guard let item = result.cells[address]?.richTextSI else { continue }
            let outer = [root] + root.children(localName: "sheetData") + ancestors
            var string = item.detached(from: outer.reduce(into: [:]) { $0 = $1.scope(in: $0) })
            string.name = "si"
            result.cells[address]?.richTextSI = string
        }
        for member in rowState.unresolvedMembers {
            if let master = rowState.sharedFormulas[member.group] {
                let formula = shiftedFormula(master, to: member.address)
                try SpreadsheetXML.chargeMemory(formula.utf8.count, to: &remaining)
                result.cells[member.address]?.formula = formula
                result.cells[member.address]?.usesImplicitIntersection = true
                result.cells[member.address]?.isSpilledValue = false
            }
        }
        if rowState.unorderedCells, !rowState.spills.isEmpty {
            var spills = SpillIndex()
            for address in result.cells.keys.sorted() {
                guard let cell = result.cells[address] else { continue }
                if let range = cell.spillTargetRange, range.start == address {
                    spills.insert(range)
                } else if cell.formula == nil {
                    result.cells[address]?.isSpilledValue = spills.anchor(at: address) != nil
                }
            }
        }
        result.dataTables = rowState.dataTables
        result.recordArrayResults()
        try readViewAndColumnProperties(root, themePalette: home.theme, into: &result)

        if let merges = root.firstChild(localName: "mergeCells") {
            result.mergedRanges = try merges.children(localName: "mergeCell").map {
                try CellRange($0[attribute: "ref"] ?? "")
            }
        }
        result.conditionalFormats = readConditionalFormats(root, dxfStyles: dxfStyles, home: home)
        result.dataValidations = readDataValidations(root)
        result.pageSetup = readPageSetup(root)
        result.printLayout = WorksheetPrintLayout(root)
        result.sparklineGroups = SparklineXMLCodec.parse(from: root)

        let sheetRels = Dictionary(
            package.relationships(for: sheetPath).map { ($0.id, $0) },
            uniquingKeysWith: { a, _ in a }
        )
        readHyperlinks(root, sheetRels: sheetRels, into: &result)
        readTablesAndComments(root, context: ctx, sheetRels: sheetRels, into: &result)
        if !result.hiddenRows.isEmpty {
            let tables = result.tables.compactMap(\.sourceTableElement)
            for owner in [root] + tables {
                if let filter = owner.firstChild(localName: "autoFilter") {
                    result.recordFilteredRows(filter, uses1904: ctx.epoch1904)
                }
            }
        }
        result.previousTables = nil
        return (result, root)
    }

    static func estimateCellCountHint(_ sheetData: Data, remaining: Int) -> Int {
        guard sheetData.count >= 65_536 else { return 0 }
        // Guard above ensures bytes.count >= 65_536, so i + 2 < bytes.count for every i in 0..<(bytes.count - 2).
        return sheetData.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) -> Int in
            var count = 0
            for i in 0..<(bytes.count - 2) where bytes[i] == 60 {
                if bytes[i + 1] == 33 { return 0 } // comments or CDATA may contain arbitrary markup
                if bytes[i + 1] == 99, bytes[i + 2] == 32 { count += 1 }
            }
            return min(count, bytes.count / 24, remaining / 192, CellAddress.maxRow)
        }
    }

    private mutating func recordFilteredRows(_ filter: SwiftOfficeCore.XMLElement, uses1904: Bool) {
        guard let ref = filter[attribute: "ref"], let range = try? CellRange(ref) else { return }
        let hidden = hiddenRows.filter { $0 > range.start.row && $0 <= range.end.row }
        for column in filter.children(localName: "filterColumn") where !column.elementChildren.isEmpty {
            guard let offset = column[attribute: "colId"].flatMap(Int.init), (0..<range.columnCount).contains(offset) else { continue }
            let index = range.start.column + offset
            if let list = column.firstChild(localName: "filters"), list.children(localName: "dateGroupItem").isEmpty {
                var allowed = Set(list.children(localName: "filter").compactMap { $0[attribute: "val"]?.lowercased() })
                if SpreadsheetXML.flag(list[attribute: "blank"]) { allowed.insert("") }
                for row in hidden {
                    let display = self[row, index]?.displayText(uses1904DateSystem: uses1904) ?? ""
                    if !allowed.contains(display.lowercased()) { filteredRows.insert(row) }
                }
            } else if let custom = column.firstChild(localName: "customFilters") {
                let ops = ["equal": "=", "notEqual": "<>", "lessThan": "<", "greaterThan": ">",
                           "lessThanOrEqual": "<=", "greaterThanOrEqual": ">="]
                let all = SpreadsheetXML.flag(custom[attribute: "and"])
                let tests = custom.children(localName: "customFilter").compactMap { item -> CriteriaMatcher? in
                    guard let op = ops[item[attribute: "operator"] ?? "equal"], let value = item[attribute: "val"] else { return nil }
                    return CriteriaMatcher(criteria: .text(op + value), uses1904DateSystem: uses1904)
                }
                for row in hidden {
                    let value = ScalarValue(self[row, index]?.value ?? .blank)
                    let passes = all ? tests.allSatisfy { $0.matches(value) } : tests.contains { $0.matches(value) }
                    if !passes { filteredRows.insert(row) }
                }
            } else {
                // Icon, colour and date-group filters only expose their saved visibility here.
                filteredRows.formUnion(hidden)
            }
        }
    }

    private static func readViewAndColumnProperties(
        _ root: SwiftOfficeCore.XMLElement,
        themePalette: [String],
        into result: inout Worksheet
    ) throws {
        if let tabNode = root.firstChild(localName: "sheetPr")?.firstChild(localName: "tabColor") {
            result.tabColor = SpreadsheetStyles.resolveColor(tabNode, theme: themePalette)
        }
        if let pane = root.firstChild(localName: "sheetViews")?
            .firstChild(localName: "sheetView")?
            .firstChild(localName: "pane"),
           let state = pane[attribute: "state"], state.hasPrefix("frozen") {
            let cols = pane[attribute: "xSplit"].flatMap(Double.init).map { clampedInt($0, min: 0, max: CellAddress.maxColumn) } ?? 0
            let rows = pane[attribute: "ySplit"].flatMap(Double.init).map { clampedInt($0, min: 0, max: CellAddress.maxRow) } ?? 0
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
                throw OfficeError.invalidWorkbook("Invalid column bounds")
            }
            columnBudget -= last - first + 1
            guard columnBudget >= 0 else { throw OfficeError.limitExceeded("Repeated column ranges") }
            let width = node[attribute: "width"].flatMap(Double.init)
            let isHidden = SpreadsheetXML.flag(node[attribute: "hidden"])
            for index in first...last {
                if let width, width.isFinite, width >= 0 { result.columnWidths[index] = width }
                if isHidden { result.hiddenColumns.insert(index) }
            }
        }
    }

    private struct CellAttrs {
        var r: String?
        var s: String?
        var t: String?
        var cm: String?
        var vm: String?

        init(_ attributes: [XMLAttribute]) {
            for attr in attributes {
                switch attr.name {
                case "r": r = attr.value
                case "s": s = attr.value
                case "t": t = attr.value
                case "cm": cm = attr.value
                case "vm": vm = attr.value
                default: break
                }
            }
        }
    }

    private static func readRow(
        _ row: SwiftOfficeCore.XMLElement,
        context ctx: WorksheetReadContext,
        state: inout SheetRowReadState,
        remaining: inout Int,
        into result: inout Worksheet
    ) throws {
        var rAttr: String?
        var htAttr: String?
        var hiddenAttr: String?
        var rowStyleAttr: String?
        for attr in row.attributes {
            switch attr.name {
            case "r": rAttr = attr.value
            case "ht": htAttr = attr.value
            case "hidden": hiddenAttr = attr.value
            case "s": rowStyleAttr = attr.value
            default: break
            }
        }
        let index = rAttr.flatMap(parseASCIINonNegativeInt) ?? state.previousRow + 1
        guard (1...CellAddress.maxRow).contains(index) else {
            throw OfficeError.invalidAddress(String(index))
        }
        if index <= state.previousRow {
            result.sourceRowsAscending = false
            state.unorderedCells = true
        }
        // The fallback writer keeps the last XML row at each index, including its masters.
        if !result.sourceRowsAscending { result.sourceSharedMasters[index] = nil }
        state.previousRow = index
        if let height = htAttr.flatMap(Double.init), height.isFinite, height >= 0 {
            result.rowHeights[index] = height
        }
        if SpreadsheetXML.flag(hiddenAttr) { result.hiddenRows.insert(index) }

        let rowStyleID: Int? = rowStyleAttr.flatMap(parseASCIINonNegativeInt)
        let hasRowStyleAttr = rowStyleAttr != nil
        let defaultStyle = ctx.styles[0]
        let defaultIsDate = ctx.isDateStyles[0]
        var column = 0
        for case .element(let cell) in row.children where cell.hasLocalName("c") {
            let attrs = CellAttrs(cell.attributes)
            let address = try attrs.r.map { try CellAddress($0) }
                ?? CellAddress(row: index, column: column + 1)
            guard address.row == index else {
                throw OfficeError.invalidCell(address.description)
            }
            if address.column <= column { state.unorderedCells = true }
            column = address.column

            let styleID = try resolveCellStyleID(
                cellS: attrs.s, rowStyleID: rowStyleID, hasRowStyleAttr: hasRowStyleAttr,
                styleCount: ctx.styles.count, address: address
            )

            var vNode: SwiftOfficeCore.XMLElement?
            var fNode: SwiftOfficeCore.XMLElement?
            var isNode: SwiftOfficeCore.XMLElement?
            for case .element(let child) in cell.children {
                if child.name == "v" || child.hasLocalName("v") {
                    if vNode == nil { vNode = child }
                } else if child.name == "f" || child.hasLocalName("f") {
                    if fNode == nil { fNode = child }
                } else if child.name == "is" || child.hasLocalName("is") {
                    if isNode == nil { isNode = child }
                }
            }

            if fNode == nil && state.spills.isEmpty && (attrs.t == nil || attrs.t == "s" || attrs.t == "n") {
                let isDate = styleID == 0 ? defaultIsDate : ctx.isDateStyles[styleID]
                let parsedVal = try fastCellValue(
                    vNode: vNode, typeAttr: attrs.t, cellRef: attrs.r,
                    strings: ctx.strings, phonetics: ctx.phonetics, richSIs: ctx.richSIs,
                    isDateStyle: isDate, epoch1904: ctx.epoch1904
                )
                var textBytes = 0
                if case .text(let string) = parsedVal.value { textBytes = string.utf8.count }
                try SpreadsheetXML.chargeMemory(textBytes, to: &remaining)
                let cellStyle = styleID == 0 ? defaultStyle : ctx.styles[styleID]
                var builtCell = Cell(parsedVal.value, style: cellStyle)
                if let ph = parsedVal.phonetic { builtCell.phoneticText = ph }
                if let rich = parsedVal.richSI { builtCell.richTextSI = rich }
                guard result.cells.updateValue(builtCell, forKey: address) == nil else {
                    throw OfficeError.invalidCell(address.description)
                }
                continue
            }

            try readComplexCell(
                row: row, cell: cell, attrs: attrs, address: address, rowIndex: index,
                styleID: styleID, vNode: vNode, fNode: fNode, isNode: isNode,
                context: ctx, state: &state, remaining: &remaining, into: &result
            )
        }
    }

    @inline(__always)
    private static func resolveCellStyleID(
        cellS: String?,
        rowStyleID: Int?,
        hasRowStyleAttr: Bool,
        styleCount: Int,
        address: CellAddress
    ) throws -> Int {
        if let cellS {
            guard let parsed = parseASCIINonNegativeInt(cellS), parsed < styleCount else {
                throw OfficeError.invalidCell("Invalid style for \(address)")
            }
            return parsed
        }
        if hasRowStyleAttr {
            guard let rowStyleID, rowStyleID < styleCount else {
                throw OfficeError.invalidCell("Invalid style for \(address)")
            }
            return rowStyleID
        }
        return 0
    }

    private static func readComplexCell(
        row: SwiftOfficeCore.XMLElement,
        cell: SwiftOfficeCore.XMLElement,
        attrs: CellAttrs,
        address: CellAddress,
        rowIndex: Int,
        styleID: Int,
        vNode: SwiftOfficeCore.XMLElement?,
        fNode: SwiftOfficeCore.XMLElement?,
        isNode: SwiftOfficeCore.XMLElement?,
        context ctx: WorksheetReadContext,
        state: inout SheetRowReadState,
        remaining: inout Int,
        into result: inout Worksheet
    ) throws {
        let parsedCM = attrs.cm.flatMap(parseASCIINonNegativeInt)
        if let fNode, fNode[attribute: "t"] == "shared", fNode[attribute: "ref"] != nil,
           let group = fNode[attribute: "si"], attrs.r != nil {
            result.sourceSharedMasters[rowIndex, default: []].append((address, group))
        }
        let fInfo = readCellFormula(
            fNode,
            address: address,
            cellCM: parsedCM,
            dynamicArrayCMIndices: ctx.dynamicArrayCMIndices,
            state: &state
        )
        let parsedVal = try cellValue(
            vNode: vNode,
            isNode: isNode,
            typeAttr: attrs.t,
            cellRef: attrs.r,
            strings: ctx.strings,
            phonetics: ctx.phonetics,
            richSIs: ctx.richSIs,
            isDateStyle: ctx.isDateStyles[styleID],
            epoch1904: ctx.epoch1904
        )
        // Shared formulas are expanded per cell, so their size is not bounded by the size of the file.
        var textBytes = fInfo.formula?.utf8.count ?? 0
        if case .text(let string) = parsedVal.value { textBytes += string.utf8.count }
        try SpreadsheetXML.chargeMemory(textBytes, to: &remaining)
        var builtCell = Cell(
            parsedVal.value,
            style: ctx.styles[styleID],
            formula: fInfo.formula,
            phoneticText: parsedVal.phonetic
        )
        if case .error = parsedVal.value, let vm = attrs.vm.flatMap(Int.init), let record = ctx.richErrors[vm] {
            builtCell.value = .error(record.error)
            builtCell.richError = record
        }
        builtCell.usesImplicitIntersection = fInfo.formula != nil && fInfo.legacyRange == nil
            && !(parsedCM.map(ctx.dynamicArrayCMIndices.contains) ?? false)
        if let spillRange = fInfo.spillRange { builtCell.spillTargetRange = spillRange }
        if let legacyRange = fInfo.legacyRange { builtCell.legacyArrayRange = legacyRange }
        if let richSI = parsedVal.richSI { builtCell.richTextSI = richSI }
        if attrs.t == "inlineStr", let rich = parsedVal.richSI,
           rich.mixesNamespaces || !row.scope(in: [:]).isEmpty || !cell.scope(in: [:]).isEmpty {
            state.prefixedRichText.append((address, [row, cell].map { .init($0.name, attributes: $0.attributes) }))
        }
        if fInfo.formula == nil && state.spills.anchor(at: address) != nil {
            builtCell.isSpilledValue = true
        }
        guard result.cells.updateValue(builtCell, forKey: address) == nil else {
            throw OfficeError.invalidCell(address.description)
        }
    }

    private static func shiftedFormula(
        _ master: (anchor: CellAddress, expression: String), to address: CellAddress
    ) -> String {
        SpreadsheetXML.shiftSharedFormula(master.expression, from: master.anchor, to: address)
    }

    private static func readCellFormula(
        _ fNode: SwiftOfficeCore.XMLElement?,
        address: CellAddress,
        cellCM: Int?,
        dynamicArrayCMIndices: Set<Int>,
        state: inout SheetRowReadState
    ) -> (formula: String?, spillRange: CellRange?, legacyRange: CellRange?) {
        guard let fNode else { return (nil, nil, nil) }
        var rawFormula = ExcelNameNormalizer.stripXMLQualification(fNode.textContent)
        if rawFormula.hasPrefix("=") { rawFormula.removeFirst() }
        if fNode[attribute: "t"] == "shared", let si = fNode[attribute: "si"].flatMap(Int.init) {
            if !rawFormula.isEmpty {
                state.sharedFormulas[si] = (address, rawFormula)
                return (rawFormula, nil, nil)
            }
            if let master = state.sharedFormulas[si] {
                return (shiftedFormula(master, to: address), nil, nil)
            }
            state.unresolvedMembers.append((address, si))
            return (nil, nil, nil)
        }
        if fNode[attribute: "t"] == "dataTable" {
            state.dataTables[address] = fNode
            return (nil, nil, nil)
        }
        if fNode[attribute: "t"] == "array" {
            guard !rawFormula.isEmpty else { return (nil, nil, nil) }
            let parsedRange: CellRange = {
                if let refAttr = fNode[attribute: "ref"] {
                    if let rng = try? CellRange(refAttr) { return rng }
                    if let single = try? CellAddress(refAttr) {
                        return CellRange(uncheckedStart: single, end: single)
                    }
                }
                return CellRange(uncheckedStart: address, end: address)
            }()
            let isDynamicArray = cellCM.map { dynamicArrayCMIndices.contains($0) } ?? false
            if isDynamicArray {
                if parsedRange.start == address && (parsedRange.rowCount > 1 || parsedRange.columnCount > 1) {
                    state.spills.insert(parsedRange)
                }
                return (rawFormula, parsedRange, nil)
            }
            return (rawFormula, nil, parsedRange)
        }
        return (rawFormula.isEmpty ? nil : rawFormula, nil, nil)
    }

    private static func readHyperlinks(
        _ root: SwiftOfficeCore.XMLElement,
        sheetRels: [String: OPCRelationship],
        into result: inout Worksheet
    ) {
        guard let hyperlinksNode = root.firstChild(localName: "hyperlinks") else { return }
        for linkNode in hyperlinksNode.children(localName: "hyperlink") {
            guard let ref = linkNode[attribute: "ref"],
                  let target = hyperlinkTarget(of: linkNode, relationships: sheetRels) else { continue }
            let targetAddrs: [CellAddress]
            if let range = try? CellRange(ref), range.rowCount * range.columnCount > 4096 {
                result.hyperlinkRanges[range.start] = range
                targetAddrs = [range.start]
            } else {
                targetAddrs = resolveHyperlinkAddresses(ref: ref)
            }
            for addr in targetAddrs {
                var existing = result.cells[addr] ?? Cell()
                existing.hyperlink = target
                result.cells[addr] = existing
            }
        }
    }

    static func hyperlinkTarget(
        of node: SwiftOfficeCore.XMLElement,
        relationships: [String: OPCRelationship]
    ) -> String? {
        let location = node[attribute: "location"].flatMap { $0.isEmpty ? nil : $0 }
        guard let id = node.attribute(localName: "id"), let link = relationships[id] else { return location }
        let target = location.map { link.target + "#" + $0 } ?? link.target
        return target.isEmpty ? nil : target
    }

    static func resolveHyperlinkAddresses(ref: String) -> [CellAddress] {
        if let single = try? CellAddress(ref) {
            return [single]
        }
        guard let range = try? CellRange(ref),
              range.rowCount * range.columnCount <= 4096 else {
            return []
        }
        var addrs: [CellAddress] = []
        for r in range.start.row...range.end.row {
            for c in range.start.column...range.end.column {
                addrs.append(CellAddress(uncheckedRow: r, column: c))
            }
        }
        return addrs
    }

    private static func readTablesAndComments(
        _ root: SwiftOfficeCore.XMLElement,
        context ctx: WorksheetReadContext,
        sheetRels: [String: OPCRelationship],
        into result: inout Worksheet
    ) {
        if let tableParts = root.firstChild(localName: "tableParts") {
            for tp in tableParts.children(localName: "tablePart") {
                guard let rid = tp.attribute(localName: "id"),
                      let rel = sheetRels[rid], rel.type.hasSuffix("/table"),
                      let tPath = try? SpreadsheetXML.path(rel, from: ctx.sheetPath),
                      let tRoot = try? SpreadsheetXML.part(ctx.package, tPath, ctx.limits),
                      tRoot.localName == "table",
                      let tRef = tRoot[attribute: "ref"],
                      let tRange = (try? CellRange(tRef)) ?? (try? CellAddress(tRef)).map({
                          CellRange(uncheckedStart: $0, end: $0)
                      }) else { continue }
                let fallbackName = "Table\(result.tables.count + 1)"
                let tName = tRoot[attribute: "displayName"] ?? tRoot[attribute: "name"] ?? fallbackName
                let hasHeader = (tRoot[attribute: "headerRowCount"].flatMap(Int.init) ?? 1) > 0
                let hasTotals = (tRoot[attribute: "totalsRowCount"].flatMap(Int.init) ?? 0) > 0
                let cols = tRoot.firstChild(localName: "tableColumns")?
                    .children(localName: "tableColumn")
                    .compactMap { $0[attribute: "name"].map(SpreadsheetXML.unescape) } ?? []
                var tbl = SpreadsheetTable(
                    name: tName,
                    sheetName: ctx.sheetName,
                    range: tRange,
                    columnNames: cols,
                    hasHeaderRow: hasHeader,
                    hasTotalsRow: hasTotals
                )
                tbl.sourceTableElement = tRoot
                tbl.sourcePath = tPath
                result.tables.append(tbl)
            }
        }

        for rel in ctx.package.relationships(for: ctx.sheetPath) where !rel.isExternal {
            if rel.type.hasSuffix("/comments") {
                guard let cPath = try? SpreadsheetXML.path(rel, from: ctx.sheetPath),
                      let cRoot = try? SpreadsheetXML.part(ctx.package, cPath, ctx.limits),
                      cRoot.localName == "comments" else { continue }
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
            } else if rel.type.hasSuffix("/vmlDrawing"),
                      let vmlPath = try? SpreadsheetXML.path(rel, from: ctx.sheetPath),
                      let vmlData = try? ctx.package.partData(vmlPath, limits: ctx.limits),
                      let vmlText = String(data: vmlData, encoding: .utf8) {
                let fragments = Self.extractNonNoteVMLFragments(from: vmlText)
                if !fragments.isEmpty {
                    result.preservedNonNoteVMLFragments.append(contentsOf: fragments)
                    for vRel in ctx.package.relationships(for: vmlPath) {
                        result.preservedVMLRelationships.append(PreservedPartRelationship(vRel, from: vmlPath))
                    }
                }
            }
        }
    }

    private static func extractNonNoteVMLFragments(from vml: String) -> [String] {
        var kept: [String] = []
        for tagName in ["v:shapetype", "v:shape"] {
            let openPrefix = "<\(tagName)"
            let closeToken = "</\(tagName)>"
            var searchStart = vml.startIndex
            while let openRange = vml.range(of: openPrefix, range: searchStart..<vml.endIndex) {
                let afterTag = openRange.upperBound
                if afterTag < vml.endIndex {
                    let ch = vml[afterTag]
                    guard ch == " " || ch == "\t" || ch == "\r" || ch == "\n" || ch == ">" || ch == "/" else {
                        searchStart = afterTag
                        continue
                    }
                }
                guard let gtRange = vml.range(of: ">", range: afterTag..<vml.endIndex) else { break }
                let headerSlice = vml[openRange.lowerBound..<gtRange.upperBound]
                let fragment: String
                if headerSlice.dropLast().hasSuffix("/") {
                    fragment = String(headerSlice)
                    searchStart = gtRange.upperBound
                } else if let closeRange = vml.range(of: closeToken, range: gtRange.upperBound..<vml.endIndex) {
                    fragment = String(vml[openRange.lowerBound..<closeRange.upperBound])
                    searchStart = closeRange.upperBound
                } else {
                    break
                }
                if tagName == "v:shapetype" {
                    if !fragment.contains("_x0000_t202") { kept.append(fragment) }
                } else if !fragment.contains("ObjectType=\"Note\"") && !fragment.contains("ObjectType='Note'") {
                    kept.append(fragment)
                }
            }
        }
        return kept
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
            let allowsBlank = node[attribute: "allowBlank"].map(SpreadsheetXML.flag) ?? false
            let showInput = node[attribute: "showInputMessage"].map(SpreadsheetXML.flag) ?? false
            let showError = node[attribute: "showErrorMessage"].map(SpreadsheetXML.flag) ?? false
            let errStyle = node[attribute: "errorStyle"]
                .flatMap(DataValidation.ErrorStyle.init(rawValue:)) ?? .stop
            return DataValidation(
                ranges: ranges,
                type: vType,
                operator: op,
                allowsBlank: allowsBlank,
                showsInputMessage: showInput,
                showsErrorMessage: showError,
                errorStyle: errStyle,
                formula1: node.firstChild(localName: "formula1")?.textContent,
                formula2: node.firstChild(localName: "formula2")?.textContent,
                promptTitle: node[attribute: "promptTitle"].map(SpreadsheetXML.unescape),
                prompt: node[attribute: "prompt"].map(SpreadsheetXML.unescape),
                errorTitle: node[attribute: "errorTitle"].map(SpreadsheetXML.unescape),
                error: node[attribute: "error"].map(SpreadsheetXML.unescape)
            )
        }
    }

    private static func parseConditionalRuleType(_ raw: String) -> ConditionalFormatRule.RuleType? {
        switch raw {
        case "containsBlanks": return .blanks
        case "notContainsBlanks": return .notBlanks
        default: return ConditionalFormatRule.RuleType(rawValue: raw)
        }
    }

    private static func readConditionalFormats(
        _ root: SwiftOfficeCore.XMLElement,
        dxfStyles: [CellStyle],
        home: SpreadsheetImport
    ) -> [ConditionalFormatRule] {
        var rules: [ConditionalFormatRule] = []
        func add(_ rule: ConditionalFormatRule, main: ConditionalFormatElement?, extended: ConditionalFormatElement?) {
            var rule = rule
            rule.source.value = ConditionalFormatSource(home: home, main: main, extended: extended, read: rule)
            rules.append(rule)
        }
        let extended = ConditionalFormatExtension.rules(in: root)
        let additions = extended.filter { !$0.isIndependent }.compactMap { rule in rule.id.map { ($0.lowercased(), rule) } }
        let additionsByID = Dictionary(additions, uniquingKeysWith: { first, _ in first })
        let scope = root.scope(in: [:])
        for cfNode in root.children(localName: "conditionalFormatting") {
            let ranges = SpreadsheetXML.parseSqref(cfNode[attribute: "sqref"])
            guard !ranges.isEmpty else { continue }
            let container = ConditionalFormatContainer(cfNode, in: scope, isExtended: false)
            for (position, node) in container.rules.enumerated() {
                let style = node[attribute: "dxfId"].flatMap(Int.init).flatMap { dxfStyles.indices.contains($0) ? dxfStyles[$0] : nil }
                guard var rule = readConditionalFormat(
                    node, ranges: ranges, formulas: node.children(localName: "formula").map(\.textContent),
                    style: style, standardPriority: rules.count + 1, home: home
                ) else { continue }
                var details = rule.details ?? ConditionalFormatDetails()
                details.isForPivotTable = SpreadsheetXML.flag(cfNode[attribute: "pivot"])
                details.id = ConditionalFormatExtension.link(of: node)
                let addition = rule.type == .dataBar ? details.id.flatMap { additionsByID[$0.lowercased()]?.element } : nil
                if rule.type == .dataBar || rule.type == .iconSet {
                    details.graphic = node.firstChild(localName: rule.type.rawValue)?.portable(from: home)
                    details.extendedGraphic = addition?.rule.firstChild(localName: "dataBar")?.portable(from: home)
                    details.activeFormula = addition?.rule.firstChild(localName: "f")?.textContent
                }
                if details != ConditionalFormatDetails() { rule.details = details }
                let element = ConditionalFormatElement(rule: node, container: container, position: position)
                add(rule, main: element, extended: addition)
            }
        }
        for item in extended where item.isIndependent && !item.ranges.isEmpty {
            let style = item.node.firstChild(localName: "dxf").map { SpreadsheetStyles.style(ofDXF: $0, index: -1, home: home) }
            guard var rule = readConditionalFormat(
                item.node, ranges: item.ranges, formulas: item.node.children(localName: "f").map(\.textContent),
                style: style, standardPriority: rules.count + 1, home: home
            ) else { continue }
            var details = rule.details ?? ConditionalFormatDetails()
            (details.id, details.isExtended, details.isForPivotTable) = (item.id, true, item.isForPivotTable)
            if [.colorScale, .dataBar, .iconSet].contains(rule.type) {
                (details.activeFormula, rule.formulas) = (rule.formulas.first, [])
            }
            if rule.type == .dataBar || rule.type == .iconSet {
                details.extendedGraphic = item.node.firstChild(localName: rule.type.rawValue)?.portable(from: home)
            }
            rule.details = details
            add(rule, main: nil, extended: item.element)
        }
        return rules
    }

    /// What rules in both places have in common.
    private static func readConditionalFormat(
        _ ruleNode: SwiftOfficeCore.XMLElement, ranges: [CellRange], formulas: [String], style: CellStyle?,
        standardPriority: Int, home: SpreadsheetImport
    ) -> ConditionalFormatRule? {
        guard let rawType = ruleNode[attribute: "type"],
              let rType = parseConditionalRuleType(rawType) else { return nil }
        let priority = ruleNode[attribute: "priority"].flatMap(Int.init) ?? standardPriority
        let op = ruleNode[attribute: "operator"].flatMap(DataValidation.Operator.init(rawValue:))
        let scale = ruleNode.firstChild(localName: "colorScale")?.children(localName: "color").compactMap {
            SpreadsheetStyles.resolveColor($0, theme: home.theme, indexed: home.indexed)
        } ?? []
        let isBottom: Bool
        if rType == .aboveAverage, let aboveAttr = ruleNode[attribute: "aboveAverage"] {
            isBottom = !SpreadsheetXML.flag(aboveAttr)
        } else {
            isBottom = SpreadsheetXML.flag(ruleNode[attribute: "bottom"])
        }
        var rule = ConditionalFormatRule(
            ranges: ranges,
            type: rType,
            priority: priority,
            operator: op,
            formulas: formulas,
            text: ruleNode[attribute: "text"],
            rank: ruleNode[attribute: "rank"].flatMap(Int.init),
            isPercent: SpreadsheetXML.flag(ruleNode[attribute: "percent"]),
            isBottom: isBottom,
            style: style,
            colorScaleColors: scale
        )
        let stops = ruleNode.firstChild(localName: "colorScale")?.children(localName: "cfvo").compactMap(ColorScaleStop.init)
        if let stops, stops.count == scale.count, stops != ColorScaleStop.standard(count: stops.count) {
            rule.colorScaleStops = stops
        }
        var details = ConditionalFormatDetails()
        for name in ConditionalFormatDetails.attributeNames {
            guard let value = ruleNode[attribute: name], !["0", "false"].contains(value) else { continue }
            details.attributes[name] = value
        }
        if !details.attributes.isEmpty { rule.details = details }
        // Leaving it out lets the formula follow changes of the text and the range.
        if rule.formulas == [rule.standardFormula] { rule.formulas = [] }
        return rule
    }

    private static func parseASCIINonNegativeInt(_ text: String) -> Int? {
        var copy = text
        return copy.withUTF8 { buf in
            // Invariant 0 <= i <= end <= buf.count ensures buf[i] and buf[end - 1] stay in bounds while i < end.
            var i = 0
            var end = buf.count
            while i < end && (buf[i] == 0x20 || buf[i] == 0x09 || buf[i] == 0x0A || buf[i] == 0x0D) { i += 1 }
            while end > i && (buf[end - 1] == 0x20 || buf[end - 1] == 0x09 || buf[end - 1] == 0x0A || buf[end - 1] == 0x0D) {
                end -= 1
            }
            guard i < end else { return nil }
            var val = 0
            while i < end {
                let b = buf[i]
                guard b >= 0x30 && b <= 0x39 else { return nil }
                let (next, ov1) = val.multipliedReportingOverflow(by: 10)
                let (sum, ov2) = next.addingReportingOverflow(Int(b - 0x30))
                if ov1 || ov2 { return nil }
                val = sum
                i += 1
            }
            return val
        }
    }

    @inline(__always)
    private static func singleTextChild(_ node: SwiftOfficeCore.XMLElement?) -> String {
        guard let node else { return "" }
        if node.children.count == 1, case .text(let s) = node.children[0] { return s }
        if node.children.isEmpty { return "" }
        return node.textContent
    }

    private static func trimASCIIOrUnicodeWhitespace(_ raw: String) -> String {
        var copy = raw
        let needsTrim = copy.withUTF8 { buf -> Bool in
            // buf.first and buf.last are bounds-checked optionals returning nil on empty buffers.
            guard let first = buf.first, let last = buf.last else { return false }
            return first <= 0x20 || first >= 0x80 || last <= 0x20 || last >= 0x80
        }
        guard needsTrim else { return raw }
        if raw.first?.isWhitespace == true || raw.last?.isWhitespace == true {
            return raw.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return raw
    }

    private static func fastCellValue(
        vNode: SwiftOfficeCore.XMLElement?,
        typeAttr: String?,
        cellRef: String?,
        strings: [String],
        phonetics: [Int: String],
        richSIs: [Int: SwiftOfficeCore.XMLElement],
        isDateStyle: Bool,
        epoch1904: Bool
    ) throws -> (value: CellValue, phonetic: String?, richSI: SwiftOfficeCore.XMLElement?) {
        let raw = singleTextChild(vNode)
        if typeAttr == "s" {
            let value = trimASCIIOrUnicodeWhitespace(raw)
            guard !value.isEmpty else { return (.blank, nil, nil) }
            guard let id = parseASCIINonNegativeInt(value), strings.indices.contains(id) else {
                throw OfficeError.invalidCell(cellRef ?? "unknown")
            }
            let ph = phonetics.isEmpty ? nil : phonetics[id]
            let rich = richSIs.isEmpty ? nil : richSIs[id]
            return (.text(strings[id]), ph, rich)
        }
        let value = trimASCIIOrUnicodeWhitespace(raw)
        guard !value.isEmpty else { return (.blank, nil, nil) }
        guard let number = Double(value), number.isFinite else {
            throw OfficeError.invalidCell(cellRef ?? "unknown")
        }
        if isDateStyle, let date = SpreadsheetFormat.date(number, epoch1904: epoch1904) {
            return (.date(date), nil, nil)
        }
        return (.number(number), nil, nil)
    }

    private static func cellValue(
        vNode: SwiftOfficeCore.XMLElement?,
        isNode: SwiftOfficeCore.XMLElement?,
        typeAttr: String?,
        cellRef: String?,
        strings: [String],
        phonetics: [Int: String],
        richSIs: [Int: SwiftOfficeCore.XMLElement],
        isDateStyle: Bool,
        epoch1904: Bool
    ) throws -> (value: CellValue, phonetic: String?, richSI: SwiftOfficeCore.XMLElement?) {
        let raw = singleTextChild(vNode)
        let value = trimASCIIOrUnicodeWhitespace(raw)
        switch typeAttr ?? "n" {
        case "s":
            guard !value.isEmpty else { return (.blank, nil, nil) }
            guard let id = parseASCIINonNegativeInt(value), strings.indices.contains(id) else {
                throw OfficeError.invalidCell(cellRef ?? "unknown")
            }
            return (.text(strings[id]), phonetics.isEmpty ? nil : phonetics[id], richSIs.isEmpty ? nil : richSIs[id])
        case "inlineStr":
            // LibreOffice writes the result of a formula like this, in <v>.
            guard let isNode else { return (.text(SpreadsheetXML.unescape(raw)), nil, nil) }
            if isNode.children.count == 1, case .element(let t) = isNode.children[0], t.localName == "t" {
                return (.text(SpreadsheetXML.unescape(singleTextChild(t))), nil, nil)
            }
            let parsed = SpreadsheetXML.richStringWithPhonetic(isNode)
            var rich: SwiftOfficeCore.XMLElement?
            if isNode.firstChild(localName: "r") != nil {
                rich = isNode
                // A prefix is needed until its namespace is known.
                if isNode.prefix == nil { rich?.name = "si" }
            }
            return (.text(parsed.text), parsed.phonetic, rich)
        case "str":
            return (.text(SpreadsheetXML.unescape(raw)), nil, nil)
        case "b":
            let lower = value.lowercased()
            guard lower == "0" || lower == "1" || lower == "true" || lower == "false" else {
                throw OfficeError.invalidCell(cellRef ?? "unknown")
            }
            return (.boolean(lower == "1" || lower == "true"), nil, nil)
        case "e":
            return (.error(ExcelError(cellText: value)), nil, nil)
        case "d":
            guard let date = ExcelDateEngine.parseISO8601Date(value) else {
                throw OfficeError.invalidCell(cellRef ?? "unknown")
            }
            return (.date(date), nil, nil)
        case "n":
            guard !value.isEmpty else { return (.blank, nil, nil) }
            guard let number = Double(value), number.isFinite else {
                throw OfficeError.invalidCell(cellRef ?? "unknown")
            }
            if isDateStyle, let date = SpreadsheetFormat.date(number, epoch1904: epoch1904) {
                return (.date(date), nil, nil)
            }
            return (.number(number), nil, nil)
        default:
            throw OfficeError.invalidCell(cellRef ?? "unknown")
        }
    }
}
