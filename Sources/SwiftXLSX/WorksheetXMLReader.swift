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
        let phonetics: [String?]
        let richSIs: [SwiftOfficeCore.XMLElement?]
        let dynamicArrayCMIndices: Set<Int>
        let epoch1904: Bool
        let limits: SecurityLimits
    }

    static func read(
        _ root: SwiftOfficeCore.XMLElement,
        name: String,
        sheetPath: String,
        package: OPCPackage,
        styles: [CellStyle],
        isDateStyles: [Bool],
        dxfStyles: [CellStyle],
        themePalette: [String],
        strings: [String],
        phonetics: [String?],
        richSIs: [SwiftOfficeCore.XMLElement?] = [],
        dynamicArrayCMIndices: Set<Int> = [],
        epoch1904: Bool,
        limits: SecurityLimits,
        remaining: inout Int
    ) throws -> Worksheet {
        guard root.localName == "worksheet", let data = root.firstChild(localName: "sheetData") else {
            throw SpreadsheetError.invalidWorkbook("Expected worksheet and sheetData")
        }
        let ctx = WorksheetReadContext(
            sheetName: name,
            sheetPath: sheetPath,
            package: package,
            styles: styles,
            isDateStyles: isDateStyles,
            dxfStyles: dxfStyles,
            themePalette: themePalette,
            strings: strings,
            phonetics: phonetics,
            richSIs: richSIs,
            dynamicArrayCMIndices: dynamicArrayCMIndices,
            epoch1904: epoch1904,
            limits: limits
        )
        var result = Worksheet(name: name)
        try readViewAndColumnProperties(root, themePalette: themePalette, into: &result)
        try readSheetDataRows(data, context: ctx, remaining: &remaining, into: &result)

        if let merges = root.firstChild(localName: "mergeCells") {
            result.mergedRanges = try merges.children(localName: "mergeCell").map {
                try CellRange($0[attribute: "ref"] ?? "")
            }
        }
        result.conditionalFormats = readConditionalFormats(root, dxfStyles: dxfStyles, theme: themePalette)
        result.dataValidations = readDataValidations(root)
        result.pageSetup = readPageSetup(root)
        result.sparklineGroups = SparklineXMLCodec.parse(from: root)

        let sheetRels = Dictionary(
            package.relationships(for: sheetPath).map { ($0.id, $0) },
            uniquingKeysWith: { a, _ in a }
        )
        readHyperlinks(root, sheetRels: sheetRels, into: &result)
        readTablesAndComments(root, context: ctx, sheetRels: sheetRels, into: &result)
        return result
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
            let isHidden = SpreadsheetXML.flag(node[attribute: "hidden"])
            for index in first...last {
                if let width, width.isFinite, width >= 0 { result.columnWidths[index] = width }
                if isHidden { result.hiddenColumns.insert(index) }
            }
        }
    }

    private static func preScanSharedFormulaMasters(
        _ data: SwiftOfficeCore.XMLElement
    ) -> [Int: (anchor: CellAddress, expression: String)] {
        var masters: [Int: (anchor: CellAddress, expression: String)] = [:]
        var prevRow = 0
        for row in data.children(localName: "row") {
            let rIdx = row[attribute: "r"].flatMap(Int.init) ?? prevRow + 1
            guard (1...CellAddress.maxRow).contains(rIdx) else { continue }
            prevRow = rIdx
            var col = 0
            for cell in row.children(localName: "c") {
                let addr = (cell[attribute: "r"].flatMap { try? CellAddress($0) })
                    ?? (try? CellAddress(row: rIdx, column: col + 1))
                guard let addr else { continue }
                col = addr.column
                guard let fNode = cell.firstChild(localName: "f"),
                      fNode[attribute: "t"] == "shared",
                      let si = fNode[attribute: "si"].flatMap(Int.init) else { continue }
                let expr = ExcelNameNormalizer.stripXMLQualification(fNode.textContent)
                if !expr.isEmpty {
                    masters[si] = (addr, expr)
                }
            }
        }
        return masters
    }

    private static func readSheetDataRows(
        _ data: SwiftOfficeCore.XMLElement,
        context ctx: WorksheetReadContext,
        remaining: inout Int,
        into result: inout Worksheet
    ) throws {
        var sharedFormulas = preScanSharedFormulaMasters(data)
        var activeSpillRanges: [CellRange] = []
        var previous = 0
        for row in data.children(localName: "row") {
            let index = row[attribute: "r"].flatMap(Int.init) ?? previous + 1
            guard (1...CellAddress.maxRow).contains(index) else {
                throw SpreadsheetError.invalidAddress(String(index))
            }
            previous = index
            if let height = row[attribute: "ht"].flatMap(Double.init), height.isFinite, height >= 0 {
                result.rowHeights[index] = height
            }
            if SpreadsheetXML.flag(row[attribute: "hidden"]) { result.hiddenRows.insert(index) }

            let rowStyleAttr = row[attribute: "s"]
            var column = 0
            for cell in row.children(localName: "c") {
                let address = try cell[attribute: "r"].map { try CellAddress($0) }
                    ?? CellAddress(row: index, column: column + 1)
                guard address.row == index, result.cells[address] == nil else {
                    throw SpreadsheetError.invalidCell(address.description)
                }
                column = address.column
                let styleIndex = cell[attribute: "s"] ?? rowStyleAttr ?? "0"
                guard let id = Int(styleIndex), ctx.styles.indices.contains(id) else {
                    throw SpreadsheetError.invalidCell("Invalid style for \(address)")
                }
                let cellCM = cell[attribute: "cm"].flatMap(Int.init)
                let fInfo = readCellFormula(
                    cell.firstChild(localName: "f"),
                    address: address,
                    cellCM: cellCM,
                    dynamicArrayCMIndices: ctx.dynamicArrayCMIndices,
                    sharedFormulas: &sharedFormulas,
                    activeSpillRanges: &activeSpillRanges
                )
                let parsedVal = try cellValue(
                    cell,
                    strings: ctx.strings,
                    phonetics: ctx.phonetics,
                    richSIs: ctx.richSIs,
                    isDateStyle: ctx.isDateStyles[id],
                    epoch1904: ctx.epoch1904
                )
                if case .text(let string) = parsedVal.value { remaining -= string.utf8.count }
                guard remaining >= 0 else {
                    throw OfficeError.securityLimitExceeded("Expanded spreadsheet strings")
                }
                var builtCell = Cell(
                    parsedVal.value,
                    style: ctx.styles[id],
                    formula: fInfo.formula,
                    phoneticText: parsedVal.phonetic
                )
                builtCell.spillTargetRange = fInfo.spillRange
                builtCell.legacyArrayRange = fInfo.legacyRange
                builtCell.richTextSI = parsedVal.richSI
                if fInfo.formula == nil && !activeSpillRanges.isEmpty
                    && activeSpillRanges.contains(where: { $0.contains(address) }) {
                    builtCell.isSpilledValue = true
                }
                result.cells[address] = builtCell
            }
        }
    }

    private static func readCellFormula(
        _ fNode: SwiftOfficeCore.XMLElement?,
        address: CellAddress,
        cellCM: Int?,
        dynamicArrayCMIndices: Set<Int>,
        sharedFormulas: inout [Int: (anchor: CellAddress, expression: String)],
        activeSpillRanges: inout [CellRange]
    ) -> (formula: String?, spillRange: CellRange?, legacyRange: CellRange?) {
        guard let fNode else { return (nil, nil, nil) }
        let rawFormula = ExcelNameNormalizer.stripXMLQualification(fNode.textContent)
        if fNode[attribute: "t"] == "shared", let si = fNode[attribute: "si"].flatMap(Int.init) {
            if !rawFormula.isEmpty {
                sharedFormulas[si] = (address, rawFormula)
                return (rawFormula, nil, nil)
            }
            if let master = sharedFormulas[si] {
                let shifted = SpreadsheetXML.shiftSharedFormula(
                    master.expression, from: master.anchor, to: address
                )
                return (shifted, nil, nil)
            }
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
                    activeSpillRanges.append(parsedRange)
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
            guard let ref = linkNode[attribute: "ref"] else { continue }
            let targetAddrs = resolveHyperlinkAddresses(ref: ref)
            guard !targetAddrs.isEmpty else { continue }

            var target: String?
            if let rid = linkNode.attribute(localName: "id"), let rel = sheetRels[rid] {
                target = rel.target
                if let loc = linkNode[attribute: "location"], !loc.isEmpty {
                    target = (target ?? "") + "#" + loc
                }
            } else if let loc = linkNode[attribute: "location"], !loc.isEmpty {
                target = loc
            }
            guard let target, !target.isEmpty else { continue }
            for addr in targetAddrs {
                var existing = result.cells[addr] ?? Cell()
                existing.hyperlink = target
                result.cells[addr] = existing
            }
        }
    }

    private static func resolveHyperlinkAddresses(ref: String) -> [CellAddress] {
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
                      let tRange = try? CellRange(tRef) else { continue }
                let fallbackName = "Table\(result.tables.count + 1)"
                let tName = tRoot[attribute: "displayName"] ?? tRoot[attribute: "name"] ?? fallbackName
                let hasHeader = (tRoot[attribute: "headerRowCount"].flatMap(Int.init) ?? 1) > 0
                let hasTotals = (tRoot[attribute: "totalsRowCount"].flatMap(Int.init) ?? 0) > 0
                let cols = tRoot.firstChild(localName: "tableColumns")?
                    .children(localName: "tableColumn")
                    .compactMap { $0[attribute: "name"] } ?? []
                var tbl = SpreadsheetTable(
                    name: tName,
                    sheetName: ctx.sheetName,
                    range: tRange,
                    columnNames: cols,
                    hasHeaderRow: hasHeader,
                    hasTotalsRow: hasTotals
                )
                tbl.sourceTableElement = tRoot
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
                        let resolved = vRel.isExternal
                            ? vRel.target
                            : OPCPackage.resolveTarget(vRel.target, relativeTo: vmlPath)
                        result.preservedVMLRelationships.append(PreservedPartRelationship(
                            oldId: vRel.id, type: vRel.type, resolvedTarget: resolved, isExternal: vRel.isExternal
                        ))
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
            let allowBlank = node[attribute: "allowBlank"].map(SpreadsheetXML.flag) ?? false
            let showInput = node[attribute: "showInputMessage"].map(SpreadsheetXML.flag) ?? false
            let showError = node[attribute: "showErrorMessage"].map(SpreadsheetXML.flag) ?? false
            let errStyle = node[attribute: "errorStyle"]
                .flatMap(DataValidation.ErrorStyle.init(rawValue:)) ?? .stop
            return DataValidation(
                ranges: ranges,
                type: vType,
                operator: op,
                allowBlank: allowBlank,
                showInputMessage: showInput,
                showErrorMessage: showError,
                errorStyle: errStyle,
                formula1: node.firstChild(localName: "formula1")?.textContent,
                formula2: node.firstChild(localName: "formula2")?.textContent,
                promptTitle: node[attribute: "promptTitle"],
                prompt: node[attribute: "prompt"],
                errorTitle: node[attribute: "errorTitle"],
                error: node[attribute: "error"]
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
        theme: [String]
    ) -> [ConditionalFormatRule] {
        var rules: [ConditionalFormatRule] = []
        for cfNode in root.children(localName: "conditionalFormatting") {
            let ranges = SpreadsheetXML.parseSqref(cfNode[attribute: "sqref"])
            guard !ranges.isEmpty else { continue }
            for ruleNode in cfNode.children(localName: "cfRule") {
                guard let rawType = ruleNode[attribute: "type"],
                      let rType = parseConditionalRuleType(rawType) else { continue }
                let priority = ruleNode[attribute: "priority"].flatMap(Int.init) ?? (rules.count + 1)
                let op = ruleNode[attribute: "operator"].flatMap(DataValidation.Operator.init(rawValue:))
                let formulas = ruleNode.children(localName: "formula").map(\.textContent)
                let dxfStyle = ruleNode[attribute: "dxfId"].flatMap(Int.init).flatMap {
                    dxfStyles.indices.contains($0) ? dxfStyles[$0] : nil
                }
                let colors = ruleNode.firstChild(localName: "colorScale")?
                    .children(localName: "color")
                    .compactMap { SpreadsheetStyles.resolveColor($0, theme: theme) } ?? []
                let isBottom: Bool
                if rType == .aboveAverage, let aboveAttr = ruleNode[attribute: "aboveAverage"] {
                    isBottom = !SpreadsheetXML.flag(aboveAttr)
                } else {
                    isBottom = SpreadsheetXML.flag(ruleNode[attribute: "bottom"])
                }
                rules.append(ConditionalFormatRule(
                    ranges: ranges,
                    type: rType,
                    priority: priority,
                    operator: op,
                    formulas: formulas,
                    text: ruleNode[attribute: "text"],
                    rank: ruleNode[attribute: "rank"].flatMap(Int.init),
                    percent: SpreadsheetXML.flag(ruleNode[attribute: "percent"]),
                    bottom: isBottom,
                    style: dxfStyle,
                    colorScaleColors: colors
                ))
            }
        }
        return rules
    }

    private static func cellValue(
        _ node: SwiftOfficeCore.XMLElement,
        strings: [String],
        phonetics: [String?],
        richSIs: [SwiftOfficeCore.XMLElement?],
        isDateStyle: Bool,
        epoch1904: Bool
    ) throws -> (value: CellValue, phonetic: String?, richSI: SwiftOfficeCore.XMLElement?) {
        let value = node.firstChild(localName: "v")?.textContent ?? ""
        let invalid = SpreadsheetError.invalidCell(node[attribute: "r"] ?? "unknown")
        switch node[attribute: "t"] ?? "n" {
        case "s":
            guard let id = Int(value), strings.indices.contains(id) else { throw invalid }
            let ph = phonetics.indices.contains(id) ? phonetics[id] : nil
            let rich = richSIs.indices.contains(id) ? richSIs[id] : nil
            return (.text(strings[id]), ph, rich)
        case "inlineStr":
            guard let isNode = node.firstChild(localName: "is") else { return (.text(""), nil, nil) }
            let parsed = SpreadsheetXML.richStringWithPhonetic(isNode)
            var rich: SwiftOfficeCore.XMLElement?
            if isNode.firstChild(localName: "r") != nil {
                var asSI = isNode
                asSI.name = "si"
                rich = asSI
            }
            return (.text(parsed.text), parsed.phonetic, rich)
        case "str":
            return (.text(SpreadsheetXML.unescape(value)), nil, nil)
        case "b":
            let lower = value.lowercased()
            guard lower == "0" || lower == "1" || lower == "true" || lower == "false" else { throw invalid }
            return (.boolean(lower == "1" || lower == "true"), nil, nil)
        case "e":
            return (.error(value), nil, nil)
        case "d":
            guard let date = ExcelDateEngine.parseISO8601Date(value) else { throw invalid }
            return (.date(date), nil, nil)
        case "n":
            guard !value.isEmpty else { return (.blank, nil, nil) }
            guard let number = Double(value), number.isFinite else { throw invalid }
            if isDateStyle, let date = SpreadsheetFormat.date(number, epoch1904: epoch1904) {
                return (.date(date), nil, nil)
            }
            return (.number(number), nil, nil)
        default:
            throw invalid
        }
    }
}
