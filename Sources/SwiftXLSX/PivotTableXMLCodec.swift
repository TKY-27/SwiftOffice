import Foundation
import SwiftOfficeCore

private typealias XMLElement = SwiftOfficeCore.XMLElement
private typealias XMLDocument = SwiftOfficeCore.XMLDocument
private typealias XMLChild = SwiftOfficeCore.XMLChild

// MARK: - Shared Pivot and Sparkline XML Formatting Primitives

func pivotLocalTag(_ qualifiedName: String) -> Substring {
    if let colon = qualifiedName.firstIndex(of: ":") {
        return qualifiedName[qualifiedName.index(after: colon)...]
    }
    return Substring(qualifiedName)
}

func pivotFormatNumber(_ value: Double) -> String {
    if value.rounded(.towardZero) == value, abs(value) < 9_007_199_254_740_992.0 {
        return String(Int64(value))
    }
    return SpreadsheetFormat.canonicalNumberString(value)
}

func pivotFormatCacheDateTime(_ serial: Double, uses1904: Bool) -> String {
    let date = pivotSerialToUTCDate(serial, uses1904: uses1904)
    let totalSeconds = Int64(date.timeIntervalSince1970.rounded())
    var days = Int(totalSeconds / 86_400)
    var rem = Int(totalSeconds % 86_400)
    if rem < 0 {
        days -= 1
        rem += 86_400
    }
    let (year, month, day) = SpreadsheetFormat.civilFromExcel1899Dec30Offset(days + 25_569)
    let hour = rem / 3_600
    let minute = (rem % 3_600) / 60
    let second = rem % 60
    let pad = { (num: Int) -> String in num < 10 ? "0\(num)" : "\(num)" }
    let yearPad = SpreadsheetFormat.zeroPad(year, minDigits: 4)
    return "\(yearPad)-\(pad(month))-\(pad(day))T\(pad(hour)):\(pad(minute)):\(pad(second))"
}

func resolveWorkbookMainPartPath(in package: OPCPackage) -> String {
    if let rel = package.relationships(for: "/").first(where: {
        !$0.isExternal && ($0.type == OPCRelationshipTypes.officeDocument || $0.type.hasSuffix("/officeDocument"))
    }) {
        return OPCPackage.resolveTarget(rel.target, relativeTo: "/")
    }
    return "/xl/workbook.xml"
}

// MARK: - ECMA-376 3-Part PivotTable OPC Package Serializer

enum PivotXMLPackageWriter {
    private static let workbookMainContentType =
        "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"
    private static let customDataFieldExtURI = "{78C0D931-6437-407D-A8EE-F0AAD7539E65}"

    static func serialize(
        pivots: [PivotTable],
        workbook: Workbook,
        into package: inout OPCPackage,
        limits: SecurityLimits = .standard
    ) throws(OfficeError) {
        let workbookPartPath = resolveWorkbookMainPartPath(in: package)
        let sheetPathsByName = try resolveWorksheetPaths(
            in: package, workbookPartPath: workbookPartPath, workbook: workbook, limits: limits
        )
        let uses1904 = workbook.uses1904DateSystem
        var registeredCaches: [(cacheId: Int, relId: String)] = []

        let existing = try package.xmlPart(workbookPartPath, limits: limits)?.root.firstChild(localName: "pivotCaches")
        let reserved = Set(existing?.children(localName: "pivotCache").compactMap { $0[attribute: "cacheId"].flatMap(Int.init) } ?? [])
        let paths = SpreadsheetPartPaths(package)
        var partIndex = 0
        for pivot in pivots {
            repeat { partIndex += 1 } while reserved.contains(partIndex)
                || paths.contains("/xl/pivotCache/pivotCacheDefinition\(partIndex).xml")
                || paths.contains("/xl/pivotCache/pivotCacheRecords\(partIndex).xml")
                || paths.contains("/xl/pivotTables/pivotTable\(partIndex).xml")
            let cacheId = partIndex
            let snapshot = try PivotTableEngine.buildSnapshot(for: pivot, in: workbook, limits: limits)
            let layout = try PivotTableEngine.computeLayoutBounds(for: pivot, snapshot: snapshot, budget: limits.maxXMLNodeCount)

            let cacheDefPath = "/xl/pivotCache/pivotCacheDefinition\(partIndex).xml"
            let cacheRecPath = "/xl/pivotCache/pivotCacheRecords\(partIndex).xml"
            let pivotTablePath = "/xl/pivotTables/pivotTable\(partIndex).xml"

            let recordsDoc = try XMLTreeParser.parse(buildCacheRecordsXML(snapshot: snapshot), limits: limits)
            try package.setXMLPart(cacheRecPath, contentType: PivotTableEngine.pivotCacheRecordsContentType, document: recordsDoc)

            let recRelTarget = OPCPackage.relativeTarget(to: cacheRecPath, from: cacheDefPath)
            let recRelId = package.addRelationship(
                from: cacheDefPath,
                type: PivotTableEngine.pivotCacheRecordsRelType,
                target: recRelTarget,
                isExternal: false,
                preferredId: "rId1"
            )

            let cacheDefDoc = buildCacheDefinition(
                pivot: pivot,
                namedSource: workbook.existingNamedSource(of: pivot),
                snapshot: snapshot,
                recordsRelId: recRelId,
                uses1904: uses1904
            )
            try package.setXMLPart(
                cacheDefPath,
                contentType: PivotTableEngine.pivotCacheDefContentType,
                document: cacheDefDoc
            )

            let wbCacheTarget = OPCPackage.relativeTarget(to: cacheDefPath, from: workbookPartPath)
            let wbCacheRelId = package.addRelationship(
                from: workbookPartPath,
                type: PivotTableEngine.pivotCacheDefRelType,
                target: wbCacheTarget,
                isExternal: false,
                preferredId: nil
            )
            registeredCaches.append((cacheId, wbCacheRelId))

            let pivotDefXML = buildPivotTableDefinitionXML(
                pivot: pivot,
                cacheId: cacheId,
                snapshot: snapshot,
                layout: layout,
                uses1904: uses1904
            )
            var pivotDefDoc = try XMLTreeParser.parse(pivotDefXML, limits: limits)
            pivotDefDoc.root[attribute: "name"] = pivot.name
            pivotDefDoc.root.append(dataFields(pivot: pivot, snapshot: snapshot))
            pivotDefDoc.root.append(styleInfo(for: pivot))
            try package.setXMLPart(
                pivotTablePath,
                contentType: PivotTableEngine.pivotTableContentType,
                document: pivotDefDoc
            )

            let ptToCacheTarget = OPCPackage.relativeTarget(to: cacheDefPath, from: pivotTablePath)
            _ = package.addRelationship(
                from: pivotTablePath,
                type: PivotTableEngine.pivotCacheDefRelType,
                target: ptToCacheTarget,
                isExternal: false,
                preferredId: "rId1"
            )

            guard let targetSheetPath = sheetPathsByName[pivot.targetSheetName] else {
                throw OfficeError.missingPart(
                    "Pivot table '\(pivot.name)' has no worksheet '\(pivot.targetSheetName)'. "
                        + "Call refreshPivotTables(), which creates it."
                )
            }
            let sheetToPivotTarget = OPCPackage.relativeTarget(to: pivotTablePath, from: targetSheetPath)
            _ = package.addRelationship(
                from: targetSheetPath,
                type: PivotTableEngine.pivotTableRelType,
                target: sheetToPivotTarget,
                isExternal: false,
                preferredId: nil
            )
        }

        try injectWorkbookPivotCaches(registeredCaches, workbookPartPath: workbookPartPath, into: &package, limits: limits)
    }

    private static func styleInfo(for pivot: PivotTable) -> XMLElement {
        XMLElement("pivotTableStyleInfo", [
            ("name", pivot.styleName.isEmpty ? "PivotStyleLight16" : pivot.styleName),
            ("showRowHeaders", "1"), ("showColHeaders", "1"), ("showRowStripes", "0"),
            ("showColStripes", "0"), ("showLastColumn", "1")
        ])
    }

    private static func resolveWorksheetPaths(
        in package: OPCPackage,
        workbookPartPath: String,
        workbook: Workbook,
        limits: SecurityLimits
    ) throws(OfficeError) -> [String: String] {
        var mapping: [String: String] = [:]
        if let wbDoc = try package.xmlPart(workbookPartPath, limits: limits) {
            var relLookup: [String: String] = [:]
            for rel in package.relationships(for: workbookPartPath) where !rel.isExternal {
                relLookup[rel.id] = OPCPackage.resolveTarget(rel.target, relativeTo: workbookPartPath)
            }
            for child in wbDoc.root.children {
                guard case .element(let elem) = child, pivotLocalTag(elem.name) == "sheets" else {
                    continue
                }
                for sheetNode in elem.children {
                    guard case .element(let sheetElem) = sheetNode,
                          pivotLocalTag(sheetElem.name) == "sheet" else {
                        continue
                    }
                    if let name = sheetElem.attribute(localName: "name"),
                       let relId = sheetElem.attribute(localName: "id"),
                       let resolved = relLookup[relId] {
                        mapping[name] = resolved
                    }
                }
            }
        }
        for (idx, sheet) in workbook.sheets.enumerated() where mapping[sheet.name] == nil {
            mapping[sheet.name] = "/xl/worksheets/sheet\(idx + 1).xml"
        }
        return mapping
    }

    private static func buildCacheDefinition(
        pivot: PivotTable,
        namedSource: PivotTable.NamedSource?,
        snapshot: PivotSnapshot,
        recordsRelId: String,
        uses1904: Bool
    ) -> XMLDocument {
        var source = XMLElement("worksheetSource")
        if let namedSource {
            source[attribute: "name"] = namedSource.name
            source[attribute: "sheet"] = namedSource.sheet
        } else {
            source[attribute: "ref"] = pivot.sourceRange.description
            source[attribute: "sheet"] = pivot.sourceSheetName
        }
        let fields = snapshot.headers.enumerated().map { index, title in
            XMLElement("cacheField", [("name", title), ("numFmtId", "0")], elements: [
                sharedItems(snapshot.sharedItemsByField[index], uses1904: uses1904)
            ])
        }
        return XMLDocument(root: XMLElement("pivotCacheDefinition", [
            ("xmlns", SpreadsheetXML.namespace), ("xmlns:r", OPCNamespaces.relationships), ("r:id", recordsRelId),
            ("refreshOnLoad", "1"), ("refreshedVersion", "6"), ("createdVersion", "6"), ("recordCount", String(snapshot.allRecords.count))
        ], elements: [
            XMLElement("cacheSource", [("type", "worksheet")], elements: [source]),
            XMLElement("cacheFields", [("count", String(fields.count))], elements: fields)
        ]))
    }

    /// The flags on sharedItems follow ECMA-376 §18.10.1.90.
    private static func sharedItems(_ items: [PivotBucketKey], uses1904: Bool) -> XMLElement {
        var hasString = false, hasBlank = false, allInts = true
        var numbers: [Double] = [], dates: [Double] = []
        var group = XMLElement("sharedItems")
        for item in items {
            switch item {
            case .number(let num):
                numbers.append(num)
                if num.rounded(.towardZero) != num { allInts = false }
                group.append(XMLElement("n", [("v", pivotFormatNumber(num))]))
            case .date(let serial):
                dates.append(serial)
                group.append(XMLElement("d", [("v", pivotFormatCacheDateTime(serial, uses1904: uses1904))]))
            case .text(let str):
                hasString = true
                group.append(XMLElement("s", [("v", str)]))
            case .boolean(let flag):
                hasString = true
                group.append(XMLElement("b", [("v", flag ? "1" : "0")]))
            case .error(let code):
                hasString = true
                group.append(XMLElement("e", [("v", code.savedValue)]))
            case .blank:
                hasBlank = true
                group.append(XMLElement("m"))
            }
        }
        let categories = [hasString, !numbers.isEmpty, !dates.isEmpty].filter { $0 }.count
        if !hasString { group[attribute: "containsString"] = "0" }
        if !hasString && numbers.isEmpty { group[attribute: "containsNonDate"] = "0" }
        if !dates.isEmpty { group[attribute: "containsDate"] = "1" }
        if hasBlank { group[attribute: "containsBlank"] = "1" }
        if categories > 1 { group[attribute: "containsMixedTypes"] = "1" }
        if !hasString && !hasBlank { group[attribute: "containsSemiMixedTypes"] = "0" }
        // Next to dates, Excel does not count numbers as numbers, and refuses a file that does.
        if let first = dates.min(), let last = dates.max() {
            group[attribute: "minDate"] = pivotFormatCacheDateTime(first, uses1904: uses1904)
            group[attribute: "maxDate"] = pivotFormatCacheDateTime(last, uses1904: uses1904)
        } else if let least = numbers.min(), let most = numbers.max() {
            group[attribute: "containsNumber"] = "1"
            if allInts { group[attribute: "containsInteger"] = "1" }
            group[attribute: "minValue"] = pivotFormatNumber(least)
            group[attribute: "maxValue"] = pivotFormatNumber(most)
        }
        group[attribute: "count"] = String(items.count)
        return group
    }

    private static func buildCacheRecordsXML(snapshot: PivotSnapshot) -> String {
        var xml = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>"
            + "<pivotCacheRecords xmlns=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\" "
            + "xmlns:r=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships\" "
            + "count=\"\(snapshot.allRecords.count)\">"
        for record in snapshot.allRecords {
            xml += "<r>"
            for (colIdx, bucket) in record.enumerated() {
                let sharedIdx = snapshot.sharedIndexMaps[colIdx][bucket] ?? 0
                xml += "<x v=\"\(sharedIdx)\"/>"
            }
            xml += "</r>"
        }
        xml += "</pivotCacheRecords>"
        return xml
    }
}

// MARK: - PivotTableDefinition and Workbook CT_Workbook XML Builders

private extension PivotXMLPackageWriter {
    static func buildPivotTableDefinitionXML(
        pivot: PivotTable,
        cacheId: Int,
        snapshot: PivotSnapshot,
        layout: PivotMaterializedGrid,
        uses1904: Bool
    ) -> String {
        var xml = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>"
            + "<pivotTableDefinition xmlns=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\" "
            + "cacheId=\"\(cacheId)\" "
            + "dataOnRows=\"0\" applyNumberFormats=\"0\" applyBorderFormats=\"0\" "
            + "applyFontFormats=\"0\" applyPatternFormats=\"0\" applyAlignmentFormats=\"0\" "
            + "applyWidthHeightFormats=\"1\" dataCaption=\"Values\" updatedVersion=\"6\" "
            + "minRefreshableVersion=\"3\" useAutoFormatting=\"1\" itemPrintTitles=\"1\" "
            + "createdVersion=\"6\" indent=\"0\" compact=\"0\" compactData=\"0\" "
            + "rowGrandTotals=\"\(pivot.showsRowGrandTotals ? "1" : "0")\" "
            + "colGrandTotals=\"\(pivot.showsColumnGrandTotals ? "1" : "0")\">"

        xml += "<location ref=\"\(layout.range.description)\" "
            + "firstHeaderRow=\"\(layout.firstHeaderRowOffset)\" "
            + "firstDataRow=\"\(layout.firstDataRowOffset)\" "
            + "firstDataCol=\"\(layout.firstDataColOffset)\"/>"

        xml += buildPivotFieldsSection(pivot: pivot, snapshot: snapshot, uses1904: uses1904)
        xml += buildRowAxisSections(pivot: pivot, snapshot: snapshot)
        xml += buildColAxisSections(pivot: pivot, snapshot: snapshot)
        xml += buildPageFields(pivot: pivot, snapshot: snapshot, uses1904: uses1904)
        xml += "</pivotTableDefinition>"
        return xml
    }

    static func buildPivotFieldsSection(
        pivot: PivotTable,
        snapshot: PivotSnapshot,
        uses1904: Bool
    ) -> String {
        let rowSet = Set(snapshot.rowFieldIndices)
        let colSet = Set(snapshot.colFieldIndices)
        let valSet = Set(snapshot.valueFieldIndices)
        var filterByIndex: [Int: PivotTable.FilterField] = [:]
        for (pos, fldIdx) in snapshot.filterFieldIndices.enumerated() {
            filterByIndex[fldIdx] = pivot.filterFields[pos]
        }

        var xml = "<pivotFields count=\"\(snapshot.headers.count)\">"
        for fldIdx in 0..<snapshot.headers.count {
            let axis: String?
            if rowSet.contains(fldIdx) {
                axis = "axisRow"
            } else if colSet.contains(fldIdx) {
                axis = "axisCol"
            } else if filterByIndex[fldIdx] != nil {
                axis = "axisPage"
            } else {
                axis = nil
            }
            let dataAttr = valSet.contains(fldIdx) ? " dataField=\"1\"" : ""

            if let axisName = axis {
                let items = snapshot.sharedItemsByField[fldIdx]
                let selected = filterByIndex[fldIdx]?.selectedKeys
                let hidden = pivot.hiddenAxisItems[snapshot.headers[fldIdx]]
                let multiAttr = (selected != nil && (selected?.count ?? 0) != 1)
                    ? " multipleItemSelectionAllowed=\"1\""
                    : ""
                if items.isEmpty {
                    xml += "<pivotField axis=\"\(axisName)\"\(dataAttr) defaultSubtotal=\"0\" showAll=\"0\"\(multiAttr)/>"
                } else {
                    xml += "<pivotField axis=\"\(axisName)\"\(dataAttr) defaultSubtotal=\"0\" showAll=\"0\"\(multiAttr)>"
                    xml += "<items count=\"\(items.count)\">"
                    for (itemIdx, bucket) in items.enumerated() {
                        let token = bucket.filterToken(uses1904: uses1904).lowercased()
                        if selected?.contains(token) == false || hidden?.contains(token) == true {
                            xml += "<item h=\"1\" x=\"\(itemIdx)\"/>"
                        } else {
                            xml += "<item x=\"\(itemIdx)\"/>"
                        }
                    }
                    xml += "</items></pivotField>"
                }
            } else {
                xml += "<pivotField\(dataAttr) showAll=\"0\"/>"
            }
        }
        xml += "</pivotFields>"
        return xml
    }

    static func buildRowAxisSections(pivot: PivotTable, snapshot: PivotSnapshot) -> String {
        var xml = ""
        if !snapshot.rowFieldIndices.isEmpty {
            xml += "<rowFields count=\"\(snapshot.rowFieldIndices.count)\">"
            for fldIdx in snapshot.rowFieldIndices {
                xml += "<field x=\"\(fldIdx)\"/>"
            }
            xml += "</rowFields>"
        }

        let includeGrand = pivot.showsColumnGrandTotals && !snapshot.rowFieldIndices.isEmpty
        var rowItemsXML: [String] = []
        for tuple in snapshot.rowTuples {
            if tuple.items.isEmpty {
                rowItemsXML.append("<i/>")
            } else {
                var itemTag = "<i>"
                for (level, bucket) in tuple.items.enumerated() {
                    let fldIdx = snapshot.rowFieldIndices[level]
                    let sharedIdx = snapshot.sharedIndexMaps[fldIdx][bucket] ?? 0
                    itemTag += "<x v=\"\(sharedIdx)\"/>"
                }
                itemTag += "</i>"
                rowItemsXML.append(itemTag)
            }
        }
        if includeGrand {
            rowItemsXML.append("<i t=\"grand\"><x/></i>")
        }
        if rowItemsXML.isEmpty {
            rowItemsXML.append("<i/>")
        }
        xml += "<rowItems count=\"\(rowItemsXML.count)\">\(rowItemsXML.joined())</rowItems>"
        return xml
    }

    static func buildColAxisSections(pivot: PivotTable, snapshot: PivotSnapshot) -> String {
        var colFieldTokens: [Int] = snapshot.colFieldIndices
        if pivot.valueFields.count > 1 {
            colFieldTokens.append(-2)
        }
        var xml = ""
        if !colFieldTokens.isEmpty {
            xml += "<colFields count=\"\(colFieldTokens.count)\">"
            for token in colFieldTokens {
                xml += "<field x=\"\(token)\"/>"
            }
            xml += "</colFields>"
        }

        let valCount = max(pivot.valueFields.count, 1)
        let includeGrand = pivot.showsRowGrandTotals && !snapshot.colFieldIndices.isEmpty
        var colItemsXML: [String] = []

        for tuple in snapshot.colTuples {
            for valIdx in 0..<valCount {
                if tuple.items.isEmpty && pivot.valueFields.count <= 1 {
                    colItemsXML.append("<i/>")
                } else {
                    var itemTag = "<i>"
                    for (level, bucket) in tuple.items.enumerated() {
                        let fldIdx = snapshot.colFieldIndices[level]
                        let sharedIdx = snapshot.sharedIndexMaps[fldIdx][bucket] ?? 0
                        itemTag += "<x v=\"\(sharedIdx)\"/>"
                    }
                    if pivot.valueFields.count > 1 {
                        itemTag += "<x v=\"\(valIdx)\"/>"
                    }
                    itemTag += "</i>"
                    colItemsXML.append(itemTag)
                }
            }
        }
        if includeGrand {
            for valIdx in 0..<valCount {
                let suffix = pivot.valueFields.count > 1 ? "<x v=\"\(valIdx)\"/>" : "<x/>"
                colItemsXML.append("<i t=\"grand\">\(suffix)</i>")
            }
        }
        if colItemsXML.isEmpty {
            colItemsXML.append("<i/>")
        }
        xml += "<colItems count=\"\(colItemsXML.count)\">\(colItemsXML.joined())</colItems>"
        return xml
    }

    static func buildPageFields(
        pivot: PivotTable,
        snapshot: PivotSnapshot,
        uses1904: Bool
    ) -> String {
        var xml = ""
        if !pivot.filterFields.isEmpty {
            xml += "<pageFields count=\"\(pivot.filterFields.count)\">"
            for (pos, filterField) in pivot.filterFields.enumerated() {
                let fldIdx = snapshot.filterFieldIndices[pos]
                if let allowed = filterField.selectedKeys, allowed.count == 1, let single = allowed.first {
                    let items = snapshot.sharedItemsByField[fldIdx]
                    if let matchIdx = items.firstIndex(where: { $0.filterToken(uses1904: uses1904).lowercased() == single }) {
                        xml += "<pageField fld=\"\(fldIdx)\" item=\"\(matchIdx)\" hier=\"-1\"/>"
                        continue
                    }
                }
                xml += "<pageField fld=\"\(fldIdx)\" hier=\"-1\"/>"
            }
            xml += "</pageFields>"
        }

        return xml
    }

    static func dataFields(pivot: PivotTable, snapshot: PivotSnapshot) -> XMLElement {
        var fields = XMLElement("dataFields", [("count", String(pivot.valueFields.count))])
        for (pos, field) in pivot.valueFields.enumerated() {
            var node = XMLElement("dataField", [
                ("name", field.resolvedDisplayName), ("fld", String(snapshot.valueFieldIndices[pos])),
                ("subtotal", field.aggregation.ooxmlFunctionName)
            ])
            if let code = field.numberFormat, !code.isEmpty {
                if let id = SpreadsheetFormat.canonicalBuiltInCodeToID[code] {
                    node[attribute: "numFmtId"] = String(id)
                } else {
                    let format = XMLElement("sxlsx:numFmt", [("xmlns:sxlsx", "urn:swiftoffice:xlsx:pivot"), ("formatCode", code)])
                    let ext = XMLElement("ext", [("uri", customDataFieldExtURI)], elements: [format])
                    node.append(XMLElement("extLst", elements: [ext]))
                }
            }
            fields.append(node)
        }
        return fields
    }

    /// Structured DOM update for `<pivotCaches>` inside `workbook.xml` respecting `SpreadsheetSchemaOrder.workbook`.
    static func injectWorkbookPivotCaches(
        _ caches: [(cacheId: Int, relId: String)],
        workbookPartPath: String,
        into package: inout OPCPackage,
        limits: SecurityLimits = .standard
    ) throws(OfficeError) {
        guard var wbDoc = try package.xmlPart(workbookPartPath, limits: limits) else {
            throw OfficeError.missingPart(workbookPartPath)
        }
        let hasRelNamespace = wbDoc.root.attributes.contains {
            $0.name == "xmlns:r" || $0.value == OPCNamespaces.relationships
        }
        if !hasRelNamespace {
            wbDoc.root[attribute: "xmlns:r"] = OPCNamespaces.relationships
        }
        let cacheElements: [XMLElement] = caches.map { entry in
            XMLElement("pivotCache", [("cacheId", String(entry.cacheId)), ("r:id", entry.relId)])
        }
        var pivotCachesElement = wbDoc.root.firstChild(localName: "pivotCaches") ?? XMLElement("pivotCaches")
        for cache in cacheElements { pivotCachesElement.append(cache) }
        wbDoc.root.replaceOrderedChild(
            "pivotCaches",
            with: pivotCachesElement,
            order: SpreadsheetSchemaOrder.workbook
        )
        let normWb = OPCPackage.normalizePartPath(workbookPartPath)
        let contentType = package.overrideContentTypes[normWb] ?? workbookMainContentType
        try package.setXMLPart(normWb, contentType: contentType, document: wbDoc)
    }
}

// MARK: - ECMA-376 PivotTable OPC Package Reader

struct ImportedPivot: Sendable {
    var model: PivotTable
    let path: String
    let resultRange: CellRange
    let recordCount: Int?
    /// Whether a refresh made the saved parts outdated.
    var isStale = false
}

enum PivotXMLPackageReader {
    private struct ParsedCacheInfo {
        let sourceSheetName: String
        let sourceRange: CellRange
        let fieldNames: [String]
        let sharedTokens: [[String]]
        let namedSource: PivotTable.NamedSource?
    }

    /// `names` are those of the workbook. Pivot tables with a source that cannot be found are added to `issues`.
    static func readAll(
        from package: OPCPackage,
        sheets: [Worksheet],
        names: [String: String] = [:],
        limits: SecurityLimits,
        issues: inout [ValidationIssue]
    ) throws(OfficeError) -> (pivots: [ImportedPivot], caches: [String: String]) {
        let wbContext = try loadWorkbookContext(from: package, sheets: sheets, limits: limits)
        var results: [ImportedPivot] = []
        var caches: [String: String] = [:]
        var visitedPivotPaths: Set<String> = []

        func readPart(_ path: String) -> XMLDocument? {
            do {
                if let document = try package.xmlPart(path, limits: limits) { return document }
            } catch {
                // An opaque pivot stays in the package. Other pivots may have independent, valid caches.
            }
            issues.append(ValidationIssue(
                severity: .warning, code: "XLSX_PIVOT_PART_UNREADABLE", location: .part(path),
                message: "A pivot table or its cache could not be read. Refresh skips this pivot table."
            ))
            return nil
        }

        for sheetEntry in wbContext.orderedSheets {
            for rel in package.relationships(for: sheetEntry.path)
            where !rel.isExternal && rel.type.hasSuffix("/pivotTable") {
                let pivotPath = OPCPackage.canonicalPartKey(OPCPackage.resolveTarget(rel.target, relativeTo: sheetEntry.path))
                guard visitedPivotPaths.insert(pivotPath).inserted,
                      let pivotDoc = readPart(pivotPath) else {
                    continue
                }
                guard let cachePath = resolveCachePath(
                    pivotPath: pivotPath,
                    pivotRoot: pivotDoc.root,
                    cacheById: wbContext.cachePathsById,
                    in: package
                ) else { continue }
                // A pivot can refer to its cache only by cacheId, even when its source is not modeled.
                caches[pivotPath] = cachePath
                guard let cacheDoc = readPart(cachePath) else { continue }
                guard let cacheInfo = parseCacheDefinition(cacheDoc.root, sheets: sheets, names: names) else {
                    if hasLocalSource(cacheDoc.root) {
                        issues.append(ValidationIssue(
                            severity: .warning, code: "XLSX_PIVOT_SOURCE_UNKNOWN", location: .part(pivotPath),
                            message: "The source of a pivot table was not found, so refreshPivotTables() leaves the table as it is."
                        ))
                    }
                    continue
                }
                if let parsed = parsePivotDefinition(
                    pivotDoc.root,
                    targetSheetName: sheetEntry.name,
                    cache: cacheInfo
                ) {
                    var model = parsed
                    model.namedSource = cacheInfo.namedSource
                    let ref = pivotDoc.root.firstChild(localName: "location")?[attribute: "ref"]
                    let range = ref.flatMap { try? CellRange($0) }
                        ?? CellRange(uncheckedStart: model.targetOrigin, end: model.targetOrigin)
                    results.append(ImportedPivot(
                        model: model, path: pivotPath, resultRange: range,
                        recordCount: cacheDoc.root[attribute: "recordCount"].flatMap(Int.init)
                    ))
                }
            }
        }
        return (results, caches)
    }

    private static func loadWorkbookContext(
        from package: OPCPackage,
        sheets: [Worksheet],
        limits: SecurityLimits
    ) throws(OfficeError) -> (orderedSheets: [(name: String, path: String)], cachePathsById: [String: String]) {
        let workbookPartPath = resolveWorkbookMainPartPath(in: package)
        var relTargets: [String: String] = [:]
        for rel in package.relationships(for: workbookPartPath) where !rel.isExternal {
            relTargets[rel.id] = OPCPackage.resolveTarget(rel.target, relativeTo: workbookPartPath)
        }
        var orderedSheets: [(name: String, path: String)] = []
        var cachePathsById: [String: String] = [:]

        if let wbDoc = try package.xmlPart(workbookPartPath, limits: limits) {
            for child in wbDoc.root.children {
                guard case .element(let section) = child else { continue }
                let tag = pivotLocalTag(section.name)
                if tag == "sheets" {
                    var idx = 1
                    for node in section.children {
                        guard case .element(let elem) = node, pivotLocalTag(elem.name) == "sheet" else {
                            continue
                        }
                        let name = elem.attribute(localName: "name") ?? "Sheet\(idx)"
                        let relId = elem.attribute(localName: "id") ?? ""
                        let path = relTargets[relId] ?? "/xl/worksheets/sheet\(idx).xml"
                        orderedSheets.append((name, path))
                        idx += 1
                    }
                } else if tag == "pivotCaches" {
                    for node in section.children {
                        guard case .element(let elem) = node, pivotLocalTag(elem.name) == "pivotCache" else {
                            continue
                        }
                        if let cacheId = elem.attribute(localName: "cacheId"),
                           let relId = elem.attribute(localName: "id"),
                           let path = relTargets[relId] {
                            cachePathsById[cacheId] = path
                        }
                    }
                }
            }
        }
        if orderedSheets.isEmpty {
            for (offset, sheet) in sheets.enumerated() {
                orderedSheets.append((sheet.name, "/xl/worksheets/sheet\(offset + 1).xml"))
            }
        }
        return (orderedSheets, cachePathsById)
    }

    private static func resolveCachePath(
        pivotPath: String,
        pivotRoot: XMLElement,
        cacheById: [String: String],
        in package: OPCPackage
    ) -> String? {
        for rel in package.relationships(for: pivotPath)
        where !rel.isExternal && rel.type.hasSuffix("/pivotCacheDefinition") {
            return OPCPackage.canonicalPartKey(OPCPackage.resolveTarget(rel.target, relativeTo: pivotPath))
        }
        if let cacheId = pivotRoot.attribute(localName: "cacheId") {
            return cacheById[cacheId].map(OPCPackage.canonicalPartKey)
        }
        return nil
    }

    private static func hasLocalSource(_ root: XMLElement) -> Bool {
        let source = root.firstChild(localName: "cacheSource")?.firstChild(localName: "worksheetSource")
        return source.map { $0.attribute(localName: "id") == nil } ?? false
    }

    private static func parseCacheDefinition(
        _ root: XMLElement,
        sheets: [Worksheet],
        names: [String: String]
    ) -> ParsedCacheInfo? {
        var sourceSheet = ""
        var sourceRef = ""
        var sourceTableName = ""
        var fieldNames: [String] = []
        var sharedTokens: [[String]] = []

        for child in root.children {
            guard case .element(let section) = child else { continue }
            let tag = pivotLocalTag(section.name)
            if tag == "cacheSource" {
                for srcNode in section.children {
                    if case .element(let wsElem) = srcNode, pivotLocalTag(wsElem.name) == "worksheetSource" {
                        // An external source may have the same name as a local table. Keep it in the package only.
                        guard wsElem.attribute(localName: "id") == nil else { return nil }
                        sourceSheet = wsElem.attribute(localName: "sheet") ?? ""
                        sourceRef = wsElem.attribute(localName: "ref") ?? ""
                        sourceTableName = wsElem.attribute(localName: "name") ?? ""
                    }
                }
            } else if tag == "cacheFields" {
                for fldNode in section.children {
                    guard case .element(let fldElem) = fldNode, pivotLocalTag(fldElem.name) == "cacheField" else {
                        continue
                    }
                    fieldNames.append(fldElem.attribute(localName: "name") ?? "Column\(fieldNames.count + 1)")
                    sharedTokens.append(parseSharedItemTokens(from: fldElem))
                }
            }
        }
        var resolvedRange = try? CellRange(sourceRef)
        var namedSource: PivotTable.NamedSource?
        if sourceSheet.isEmpty || resolvedRange == nil, !sourceTableName.isEmpty {
            let source = PivotTable.NamedSource(name: sourceTableName, sheet: sourceSheet.isEmpty ? nil : sourceSheet)
            guard let area = source.area(in: sheets, names: names) else { return nil }
            (sourceSheet, resolvedRange, namedSource) = (area.sheet, area.range, source)
        }
        guard !sourceSheet.isEmpty, let parsedRange = resolvedRange else {
            return nil
        }
        return ParsedCacheInfo(
            sourceSheetName: sourceSheet,
            sourceRange: parsedRange,
            fieldNames: fieldNames,
            sharedTokens: sharedTokens,
            namedSource: namedSource
        )
    }

    private static func parseSharedItemTokens(from cacheFieldElem: XMLElement) -> [String] {
        var tokens: [String] = []
        for child in cacheFieldElem.children {
            guard case .element(let sharedElem) = child, pivotLocalTag(sharedElem.name) == "sharedItems" else {
                continue
            }
            for itemChild in sharedElem.children {
                guard case .element(let itemElem) = itemChild else { continue }
                let itemTag = pivotLocalTag(itemElem.name)
                if itemTag == "m" {
                    tokens.append("")
                } else if itemTag == "d", let raw = itemElem[attribute: "v"], let date = ExcelDateEngine.parseISO8601Date(raw) {
                    tokens.append(SpreadsheetFormat.format(Cell(.date(date)), epoch1904: false).text)
                } else if itemTag == "n", let raw = itemElem[attribute: "v"], let number = Double(raw), number.isFinite {
                    tokens.append(pivotFormatNumber(number))
                } else if itemTag == "b" {
                    let raw = itemElem.attribute(localName: "v") ?? "0"
                    tokens.append((raw == "1" || raw.lowercased() == "true") ? "TRUE" : "FALSE")
                } else {
                    tokens.append(itemElem.attribute(localName: "v") ?? "")
                }
            }
        }
        return tokens
    }

    private static func parsePivotDefinition(
        _ root: XMLElement,
        targetSheetName: String,
        cache: ParsedCacheInfo
    ) -> PivotTable? {
        let name = root.attribute(localName: "name") ?? "PivotTable1"
        let rowGrand = parseXMLBool(root.attribute(localName: "rowGrandTotals"), defaultValue: true)
        let colGrand = parseXMLBool(root.attribute(localName: "colGrandTotals"), defaultValue: true)

        var origin: CellAddress?
        var rowFields: [String] = []
        var colFields: [String] = []
        var valueFields: [PivotTable.ValueField] = []
        var pageEntries: [(fld: Int, singleItem: Int?)] = []
        var hiddenByField: [Int: Set<Int>] = [:]
        var styleName = "PivotStyleLight16"

        for child in root.children {
            guard case .element(let section) = child else { continue }
            switch pivotLocalTag(section.name) {
            case "location":
                if let ref = section.attribute(localName: "ref") {
                    origin = (try? CellRange(ref).start) ?? (try? CellAddress(ref))
                }
            case "pivotFields":
                hiddenByField = parseHiddenFieldItems(section)
            case "rowFields":
                rowFields = parseAxisFieldNames(section, fieldNames: cache.fieldNames)
            case "colFields":
                colFields = parseAxisFieldNames(section, fieldNames: cache.fieldNames)
            case "pageFields":
                pageEntries = parsePageFieldEntries(section)
            case "dataFields":
                valueFields = parseDataFields(section, fieldNames: cache.fieldNames)
            case "pivotTableStyleInfo":
                if let parsedStyle = section.attribute(localName: "name"), !parsedStyle.isEmpty {
                    styleName = parsedStyle
                }
            default:
                break
            }
        }

        guard let resolvedOrigin = origin else { return nil }
        let filters = reconstructFilterFields(
            entries: pageEntries,
            hiddenByField: hiddenByField,
            cache: cache
        )
        var pivot = PivotTable(
            name: name,
            sourceSheetName: cache.sourceSheetName,
            sourceRange: cache.sourceRange,
            targetSheetName: targetSheetName,
            targetOrigin: resolvedOrigin,
            rowFields: rowFields,
            columnFields: colFields,
            valueFields: valueFields,
            filterFields: filters,
            showsRowGrandTotals: rowGrand,
            showsColumnGrandTotals: colGrand,
            styleName: styleName
        )
        let axes = Set(rowFields + colFields)
        for (index, hidden) in hiddenByField where cache.fieldNames.indices.contains(index) {
            let field = cache.fieldNames[index]
            guard axes.contains(field) else { continue }
            let tokens = cache.sharedTokens[index]
            pivot.hiddenAxisItems[field] = Set(hidden.filter { tokens.indices.contains($0) }.map { tokens[$0].lowercased() })
        }
        let fields = root.firstChild(localName: "pivotFields")?.children(localName: "pivotField") ?? []
        for (index, field) in fields.enumerated() where cache.fieldNames.indices.contains(index) && axes.contains(cache.fieldNames[index]) {
            if !["0", "false"].contains(field.attribute(localName: "defaultSubtotal") ?? "1") {
                pivot.subtotalFields.insert(cache.fieldNames[index])
            }
        }
        return pivot
    }

    private static func parseHiddenFieldItems(_ pivotFieldsElem: XMLElement) -> [Int: Set<Int>] {
        var result: [Int: Set<Int>] = [:]
        var fldIdx = 0
        for child in pivotFieldsElem.children {
            guard case .element(let pfElem) = child, pivotLocalTag(pfElem.name) == "pivotField" else {
                continue
            }
            var hidden: Set<Int> = []
            for sub in pfElem.children {
                guard case .element(let itemsElem) = sub, pivotLocalTag(itemsElem.name) == "items" else {
                    continue
                }
                for itemNode in itemsElem.children {
                    guard case .element(let itemElem) = itemNode, pivotLocalTag(itemElem.name) == "item" else {
                        continue
                    }
                    if parseXMLBool(itemElem.attribute(localName: "h"), defaultValue: false),
                       let xStr = itemElem.attribute(localName: "x"),
                       let xIdx = Int(xStr) {
                        hidden.insert(xIdx)
                    }
                }
            }
            if !hidden.isEmpty {
                result[fldIdx] = hidden
            }
            fldIdx += 1
        }
        return result
    }

    private static func parseAxisFieldNames(_ section: XMLElement, fieldNames: [String]) -> [String] {
        var names: [String] = []
        for child in section.children {
            guard case .element(let elem) = child, pivotLocalTag(elem.name) == "field" else {
                continue
            }
            if let xStr = elem.attribute(localName: "x"),
               let idx = Int(xStr),
               fieldNames.indices.contains(idx) {
                names.append(fieldNames[idx])
            }
        }
        return names
    }

    private static func parsePageFieldEntries(_ section: XMLElement) -> [(fld: Int, singleItem: Int?)] {
        var entries: [(fld: Int, singleItem: Int?)] = []
        for child in section.children {
            guard case .element(let elem) = child, pivotLocalTag(elem.name) == "pageField" else {
                continue
            }
            if let fldStr = elem.attribute(localName: "fld"), let fld = Int(fldStr) {
                let single = elem.attribute(localName: "item").flatMap(Int.init)
                entries.append((fld, single))
            }
        }
        return entries
    }

    private static func parseDataFields(_ section: XMLElement, fieldNames: [String]) -> [PivotTable.ValueField] {
        var fields: [PivotTable.ValueField] = []
        for child in section.children {
            guard case .element(let elem) = child, pivotLocalTag(elem.name) == "dataField" else {
                continue
            }
            guard let fldStr = elem.attribute(localName: "fld"),
                  let fldIdx = Int(fldStr),
                  fieldNames.indices.contains(fldIdx) else {
                continue
            }
            let colName = fieldNames[fldIdx]
            let aggToken = elem.attribute(localName: "subtotal") ?? "sum"
            let agg = PivotTable.Aggregation(ooxmlFunctionName: aggToken) ?? .sum
            let rawDisplay = elem.attribute(localName: "name")
            let defaultTitle = "\(agg.defaultHeaderPrefix)\(colName)"
            let displayName = (rawDisplay == nil || rawDisplay == defaultTitle) ? nil : rawDisplay
            let numFmt = extractCustomNumberFormat(from: elem)
            fields.append(
                PivotTable.ValueField(
                    sourceColumn: colName,
                    displayName: displayName,
                    aggregation: agg,
                    numberFormat: numFmt
                )
            )
        }
        return fields
    }

    private static func extractCustomNumberFormat(from dataFieldElem: XMLElement) -> String? {
        for child in dataFieldElem.children {
            guard case .element(let extLst) = child, pivotLocalTag(extLst.name) == "extLst" else {
                continue
            }
            for extNode in extLst.children {
                guard case .element(let extElem) = extNode, pivotLocalTag(extElem.name) == "ext" else {
                    continue
                }
                for inner in extElem.children {
                    if case .element(let fmtElem) = inner,
                       pivotLocalTag(fmtElem.name) == "numFmt",
                       let code = fmtElem.attribute(localName: "formatCode"),
                       !code.isEmpty {
                        return code
                    }
                }
            }
        }
        if let idStr = dataFieldElem.attribute(localName: "numFmtId"),
           let fmtId = Int(idStr),
           fmtId > 0,
           let builtIn = SpreadsheetFormat.code(for: fmtId) {
            return builtIn
        }
        return nil
    }

    private static func reconstructFilterFields(
        entries: [(fld: Int, singleItem: Int?)],
        hiddenByField: [Int: Set<Int>],
        cache: ParsedCacheInfo
    ) -> [PivotTable.FilterField] {
        var filters: [PivotTable.FilterField] = []
        for entry in entries where cache.fieldNames.indices.contains(entry.fld) {
            let colName = cache.fieldNames[entry.fld]
            let tokens = cache.sharedTokens[entry.fld]
            if let singleIdx = entry.singleItem, tokens.indices.contains(singleIdx) {
                filters.append(PivotTable.FilterField(sourceColumn: colName, selectedValues: [tokens[singleIdx]]))
            } else if let hidden = hiddenByField[entry.fld], !hidden.isEmpty {
                var selected: Set<String> = []
                for (idx, token) in tokens.enumerated() where !hidden.contains(idx) {
                    selected.insert(token)
                }
                filters.append(PivotTable.FilterField(sourceColumn: colName, selectedValues: selected))
            } else {
                filters.append(PivotTable.FilterField(sourceColumn: colName, selectedValues: nil))
            }
        }
        return filters
    }

    private static func parseXMLBool(_ raw: String?, defaultValue: Bool) -> Bool {
        guard let raw else { return defaultValue }
        return raw == "1" || raw.lowercased() == "true"
    }
}
