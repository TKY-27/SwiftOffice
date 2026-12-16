import Foundation
import SwiftOfficeCore
import SwiftOfficeRender

struct SharedStringTable {
    private struct PhoneticKey: Hashable {
        let text: String
        let phonetic: String
    }

    private let sourceItems: [SwiftOfficeCore.XMLElement]
    private var items: [SwiftOfficeCore.XMLElement] = []
    private var indexByEscapedText: [String: Int] = [:]
    private var indexByTextAndPhonetic: [PhoneticKey: Int] = [:]
    private var remappedSourceIndices: [Int: Int] = [:]
    private(set) var totalReferences: Int = 0

    var isEmpty: Bool { items.isEmpty }

    init(_ existingRoot: SwiftOfficeCore.XMLElement?) {
        sourceItems = existingRoot?.children(localName: "si") ?? []
    }

    mutating func retainExistingReference(at oldIndex: Int) -> Int? {
        guard sourceItems.indices.contains(oldIndex) else { return nil }
        totalReferences += 1
        if let mapped = remappedSourceIndices[oldIndex] {
            return mapped
        }
        var si = sourceItems[oldIndex]
        if si.name != "si" {
            si.name = "si"
        }
        let children = si.elementChildren
        if children.count == 1, children[0].localName == "t" {
            let raw = children[0].textContent
            if let existing = indexByEscapedText[raw], items[existing] == si {
                remappedSourceIndices[oldIndex] = existing
                return existing
            }
            let idx = items.count
            items.append(si)
            if indexByEscapedText[raw] == nil {
                indexByEscapedText[raw] = idx
            }
            remappedSourceIndices[oldIndex] = idx
            return idx
        }
        if let existing = items.firstIndex(of: si) {
            remappedSourceIndices[oldIndex] = existing
            return existing
        }
        let idx = items.count
        items.append(si)
        remappedSourceIndices[oldIndex] = idx
        return idx
    }

    mutating func internRichSI(_ si: SwiftOfficeCore.XMLElement) -> Int {
        totalReferences += 1
        var normalized = si
        normalized.name = "si"
        if let existing = items.firstIndex(of: normalized) {
            return existing
        }
        let idx = items.count
        items.append(normalized)
        return idx
    }

    mutating func intern(
        escapedText: String,
        preserveSpace: Bool,
        escapedPhonetic: String? = nil,
        baseUTF16Count: Int = 0
    ) -> Int {
        totalReferences += 1
        if let ph = escapedPhonetic {
            let key = PhoneticKey(text: escapedText, phonetic: ph)
            if let existing = indexByTextAndPhonetic[key] {
                return existing
            }
            let idx = items.count
            let tAttrs: [(String, String)] = preserveSpace ? [("xml:space", "preserve")] : []
            let phAttrs: [(String, String)] = SpreadsheetXML.needsPreserveSpace(ph)
                ? [("xml:space", "preserve")]
                : []
            let rPhAttrs = [("sb", "0"), ("eb", String(max(0, baseUTF16Count)))]
            let si = SwiftOfficeCore.XMLElement("si", elements: [
                SwiftOfficeCore.XMLElement("t", tAttrs, text: escapedText),
                SwiftOfficeCore.XMLElement("rPh", rPhAttrs, elements: [
                    SwiftOfficeCore.XMLElement("t", phAttrs, text: ph)
                ]),
                SwiftOfficeCore.XMLElement("phoneticPr", [("fontId", "0")])
            ])
            items.append(si)
            indexByTextAndPhonetic[key] = idx
            return idx
        }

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
    private struct RetainedWorksheetMap {
        let oldNodes: [String: SwiftOfficeCore.XMLElement]
        let usedIDs: Set<Int>
        let originalRIDs: [String: String]
    }

    private struct WrittenWorksheetsResult {
        let sheetNodes: [SwiftOfficeCore.XMLElement]
        let usedPaths: Set<String>
        let wroteDynamicArrayMetadata: Bool
    }

    /// Save a SpreadsheetML package. Original, unrelated parts and unchanged cell XML are retained.
    public func data() throws -> Data {
        try data(deterministicTimestamps: true, limits: source?.limits ?? .standard)
    }

    package func data(deterministicTimestamps: Bool, limits: SecurityLimits) throws -> Data {
        try validateWorkbook()
        var package = source?.package ?? OPCPackage()
        let path = source?.workbookPath ?? "/xl/workbook.xml"
        var root = try prepareWorkbookRoot(workbookPath: path, limits: limits, into: &package)

        let wbOrder = SpreadsheetSchemaOrder.workbook
        let sheetMap = pruneRemovedSheetsAndCalcChain(workbookPath: path, root: root, package: &package)

        let stylePath = source?.stylePath ?? "/xl/styles.xml"
        if source?.stylePath == nil
            && !package.relationships(for: path).contains(where: { $0.type.hasSuffix("/styles") }) {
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

        let metadataPath: String = {
            if let rel = package.relationships(for: path).first(where: {
                !$0.isExternal && $0.type.hasSuffix("/sheetMetadata")
            }) {
                return OPCPackage.resolveTarget(rel.target, relativeTo: path)
            }
            return "/xl/metadata.xml"
        }()
        let existingMetaRoot = try? package.xmlPart(metadataPath, limits: limits)?.root
        let plannedMetadata = Self.resolveOrPlanXLDAPRMetadata(existingRoot: existingMetaRoot)

        let written = try writeAllWorksheets(
            workbookPath: path,
            sheetMap: sheetMap,
            cellMetaIndex: plannedMetadata.cellMetaIndex,
            limits: limits,
            package: &package,
            styles: &styles,
            sst: &sst
        )
        root.replaceOrderedChild(
            "sheets",
            with: SwiftOfficeCore.XMLElement("sheets", elements: written.sheetNodes),
            order: wbOrder
        )
        root.replaceOrderedChild("definedNames", with: buildDefinedNamesElement(), order: wbOrder)

        var calc = root.firstChild(localName: "calcPr") ?? SwiftOfficeCore.XMLElement("calcPr")
        calc[attribute: "fullCalcOnLoad"] = "1"
        root.replaceOrderedChild("calcPr", with: calc, order: wbOrder)

        try finalizeWorkbookParts(
            workbookPath: path,
            root: &root,
            usedPaths: written.usedPaths,
            metadataPath: metadataPath,
            metadataDocument: plannedMetadata.mergedDocument,
            wroteDynamicArrayMetadata: written.wroteDynamicArrayMetadata,
            sstPath: sstPath,
            sst: sst,
            stylePath: stylePath,
            styles: styles,
            into: &package
        )
        return try package.serialize(deterministicTimestamps: deterministicTimestamps, limits: limits)
    }

    private func prepareWorkbookRoot(
        workbookPath: String,
        limits: SecurityLimits,
        into package: inout OPCPackage
    ) throws -> SwiftOfficeCore.XMLElement {
        var root = try package.xmlPart(workbookPath, limits: limits)?.root ?? SwiftOfficeCore.XMLElement("workbook")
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
        root.replaceOrderedChild("workbookPr", with: wbPr, order: SpreadsheetSchemaOrder.workbook)
        return root
    }

    private func pruneRemovedSheetsAndCalcChain(
        workbookPath: String,
        root: SwiftOfficeCore.XMLElement,
        package: inout OPCPackage
    ) -> RetainedWorksheetMap {
        let oldSheets = root.firstChild(localName: "sheets")?.children(localName: "sheet") ?? []
        var oldNodes: [String: SwiftOfficeCore.XMLElement] = [:]
        var usedIDs = Set<Int>()
        for node in oldSheets {
            if let rid = node.attribute(localName: "id") { oldNodes[rid] = node }
            if let id = node[attribute: "sheetId"].flatMap(Int.init) { usedIDs.insert(id) }
        }
        var originalRIDs: [String: String] = [:]
        for rel in package.relationships(for: workbookPath)
        where !rel.isExternal && rel.type.hasSuffix("/worksheet") {
            originalRIDs[OPCPackage.resolveTarget(rel.target, relativeTo: workbookPath)] = rel.id
        }
        let retained = Set(sheets.compactMap(\.sourcePath))
        var removed = Set<String>()
        for (part, rid) in originalRIDs where !retained.contains(part) {
            Self.purgePart(part, from: &package)
            removed.insert(rid)
        }
        // A stale calculation chain can refer to deleted formulas. Ask Excel to rebuild it on open.
        for rel in package.relationships(for: workbookPath) where rel.type.hasSuffix("/calcChain") {
            if !rel.isExternal {
                let part = OPCPackage.resolveTarget(rel.target, relativeTo: workbookPath)
                Self.purgePart(part, from: &package)
            }
            removed.insert(rel.id)
        }
        let normWorkbookPath = OPCPackage.normalizePartPath(workbookPath)
        package.relationshipsByPart[normWorkbookPath]?.removeAll { removed.contains($0.id) }
        return RetainedWorksheetMap(oldNodes: oldNodes, usedIDs: usedIDs, originalRIDs: originalRIDs)
    }

    private func writeAllWorksheets(
        workbookPath: String,
        sheetMap: RetainedWorksheetMap,
        cellMetaIndex: Int,
        limits: SecurityLimits,
        package: inout OPCPackage,
        styles: inout SpreadsheetStyles,
        sst: inout SharedStringTable
    ) throws -> WrittenWorksheetsResult {
        var nodes = [SwiftOfficeCore.XMLElement]()
        var usedIDs = sheetMap.usedIDs
        var nextID = 1
        var usedPaths = Set<String>()

        var (nextTableFileID, usedTableNumericIDs, usedTableNamesLower) = prepareInitialTableIDState(
            in: package, limits: limits
        )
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
            if let original = sheet.sourcePath, let rid = sheetMap.originalRIDs[original],
               let old = sheetMap.oldNodes[rid], !usedPaths.contains(original) {
                node = old
                part = original
            } else {
                while usedIDs.contains(nextID) || package.hasPart("/xl/worksheets/sheet\(nextID).xml") {
                    nextID += 1
                }
                part = "/xl/worksheets/sheet\(nextID).xml"
                let rid = package.addRelationship(
                    from: workbookPath,
                    type: OPCNamespaces.relationships + "/worksheet",
                    target: OPCPackage.relativeTarget(to: part, from: workbookPath)
                )
                node = SwiftOfficeCore.XMLElement("sheet", [("sheetId", String(nextID)), ("r:id", rid)])
                usedIDs.insert(nextID)
            }
            usedPaths.insert(part)
            node[attribute: "name"] = sheet.name
            if sheet.rawVisibilityState == "hidden" || sheet.rawVisibilityState == "veryHidden" {
                node[attribute: "state"] = sheet.rawVisibilityState
            } else {
                node[attribute: "state"] = sheet.isHidden ? "hidden" : nil
            }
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
                dynamicArrayCellMetaIndex: cellMetaIndex,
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
        return WrittenWorksheetsResult(
            sheetNodes: nodes,
            usedPaths: usedPaths,
            wroteDynamicArrayMetadata: wroteDynamicArrayMetadata
        )
    }

    private func prepareInitialTableIDState(
        in package: OPCPackage,
        limits: SecurityLimits
    ) -> (nextFileID: Int, usedNumericIDs: Set<Int>, usedNamesLower: Set<String>) {
        var nextTableFileID = 1
        while package.hasPart("/xl/tables/table\(nextTableFileID).xml") { nextTableFileID += 1 }
        let usedTableNumericIDs = Self.collectExistingTableIDs(in: package, limits: limits)
        var usedTableNamesLower = Set<String>()
        for (sIdx, s) in sheets.enumerated() {
            guard let sp = s.sourcePath, source?.originals[sp]?.tables == s.tables else { continue }
            for t in s.tables {
                usedTableNamesLower.insert(
                    Self.sanitizeTableIdentifier(t.name, fallbackIndex: sIdx + 1).lowercased()
                )
            }
        }
        return (nextTableFileID, usedTableNumericIDs, usedTableNamesLower)
    }

    private func buildDefinedNamesElement() -> SwiftOfficeCore.XMLElement? {
        var definedNameElements: [SwiftOfficeCore.XMLElement] = []
        if let hiddenList = source?.hiddenDefinedNames {
            for entry in hiddenList {
                var el = entry.element
                if let sName = entry.sheetName {
                    if let newIdx = sheets.firstIndex(where: {
                        $0.name.caseInsensitiveCompare(sName) == .orderedSame
                    }) {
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
                let lookupKey = DefinedNameKey(sheetNameLower: nil, nameLower: key.lowercased())
                if var preserved = source?.preservedDefinedNameElements[lookupKey] {
                    preserved[attribute: "name"] = key
                    preserved[attribute: "localSheetId"] = nil
                    preserved.children = [.text(xmlExpr)]
                    definedNameElements.append(preserved)
                } else {
                    definedNameElements.append(
                        SwiftOfficeCore.XMLElement("definedName", [("name", key)], text: xmlExpr)
                    )
                }
            }
        }
        for (sheetIdx, sheet) in sheets.enumerated() {
            let origSheetLower = (sheet.sourcePath.flatMap { source?.originals[$0]?.name } ?? sheet.name).lowercased()
            for key in sheet.definedNames.keys.sorted() {
                if let expr = sheet.definedNames[key], !expr.isEmpty {
                    let clean = expr.hasPrefix("=") ? String(expr.dropFirst()) : expr
                    let xmlExpr = ExcelNameNormalizer.qualifyFormulaForXML(clean)
                    let lookupKey = DefinedNameKey(sheetNameLower: origSheetLower, nameLower: key.lowercased())
                    if var preserved = source?.preservedDefinedNameElements[lookupKey] {
                        preserved[attribute: "name"] = key
                        preserved[attribute: "localSheetId"] = String(sheetIdx)
                        preserved.children = [.text(xmlExpr)]
                        definedNameElements.append(preserved)
                    } else {
                        definedNameElements.append(
                            SwiftOfficeCore.XMLElement(
                                "definedName",
                                [("name", key), ("localSheetId", String(sheetIdx))],
                                text: xmlExpr
                            )
                        )
                    }
                }
            }
        }
        return definedNameElements.isEmpty
            ? nil
            : SwiftOfficeCore.XMLElement("definedNames", elements: definedNameElements)
    }

    private func finalizeWorkbookParts(
        workbookPath: String,
        root: inout SwiftOfficeCore.XMLElement,
        usedPaths: Set<String>,
        metadataPath: String,
        metadataDocument: SwiftOfficeCore.XMLDocument,
        wroteDynamicArrayMetadata: Bool,
        sstPath: String,
        sst: SharedStringTable,
        stylePath: String,
        styles: SpreadsheetStyles,
        into package: inout OPCPackage
    ) throws {
        let normWorkbookPath = OPCPackage.normalizePartPath(workbookPath)
        if wroteDynamicArrayMetadata {
            if !package.relationships(for: workbookPath).contains(where: { $0.type.hasSuffix("/sheetMetadata") }) {
                package.addRelationship(
                    from: workbookPath,
                    type: OPCNamespaces.relationships + "/sheetMetadata",
                    target: OPCPackage.relativeTarget(to: metadataPath, from: workbookPath)
                )
            }
            try package.setXMLPart(
                metadataPath,
                contentType: SpreadsheetXML.content + "sheetMetadata+xml",
                document: metadataDocument
            )
        }

        if !sst.isEmpty {
            if !package.relationships(for: workbookPath).contains(where: { $0.type.hasSuffix("/sharedStrings") }) {
                package.addRelationship(
                    from: workbookPath,
                    type: OPCNamespaces.relationships + "/sharedStrings",
                    target: OPCPackage.relativeTarget(to: sstPath, from: workbookPath)
                )
            }
            try package.setXMLPart(
                sstPath,
                contentType: SpreadsheetXML.content + "sharedStrings+xml",
                document: sst.document()
            )
        } else {
            Self.purgePart(sstPath, from: &package)
            package.relationshipsByPart[normWorkbookPath]?.removeAll { $0.type.hasSuffix("/sharedStrings") }
        }

        let mainContentType = variant.baseFormat == .xlsx
            ? variant.mainContentType
            : (SpreadsheetXML.content + "sheet.main+xml")
        let pivotSourceCellsChanged: Bool = {
            guard !pivotTables.isEmpty, let src = source else { return false }
            let sourceNames = Set(pivotTables.map { $0.sourceSheetName.lowercased() })
            return sheets.contains { sheet in
                guard sourceNames.contains(sheet.name.lowercased()),
                      let sp = sheet.sourcePath,
                      let orig = src.originals[sp] else { return true }
                return orig.cells != sheet.cells
            }
        }()
        let hadPackagePivotParts = package.partPaths.contains {
            let lower = $0.lowercased()
            return lower.hasPrefix("/xl/pivottables/") || lower.hasPrefix("/xl/pivotcache/")
        }
        let pivotsChanged = (forcePivotPartRebuild && (!pivotTables.isEmpty || hadPackagePivotParts))
            || (source?.originalPivotTables ?? []) != pivotTables
            || pivotSourceCellsChanged
        if pivotsChanged && pivotTables.isEmpty {
            root.replaceOrderedChild("pivotCaches", with: nil, order: SpreadsheetSchemaOrder.workbook)
        }
        try package.setXMLPart(
            workbookPath,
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
            package.relationshipsByPart[normWorkbookPath]?.removeAll {
                $0.type.hasSuffix("/pivotCacheDefinition")
            }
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
        if let src = source, shouldGarbageCollectOrphanParts(source: src, usedPaths: usedPaths) {
            Self.garbageCollectUnreferencedParts(in: &package)
        }
    }

    private func shouldGarbageCollectOrphanParts(source src: SpreadsheetSource, usedPaths: Set<String>) -> Bool {
        if src.originals.keys.contains(where: { !usedPaths.contains($0) }) {
            return true
        }
        for sheet in sheets {
            if sheet.drawings.contains(where: \.isAuthored) { return true }
            if let sp = sheet.sourcePath, let orig = src.originals[sp] {
                if orig.drawings != sheet.drawings || orig.comments != sheet.comments || orig.tables != sheet.tables {
                    return true
                }
            }
        }
        return false
    }

    private static func garbageCollectUnreferencedParts(in package: inout OPCPackage) {
        func collectReferenced() -> Set<String> {
            var refs = Set<String>()
            for (sourcePart, rels) in package.relationshipsByPart {
                for rel in rels where !rel.isExternal {
                    let target = OPCPackage.resolveTarget(rel.target, relativeTo: sourcePart)
                    refs.insert(OPCPackage.normalizePartPath(target))
                }
            }
            return refs
        }
        let stagePrefixes: [[String]] = [
            ["/xl/drawings/", "/xl/comments", "/xl/tables/"],
            ["/xl/charts/"],
            ["/xl/media/"]
        ]
        for prefixes in stagePrefixes {
            let live = collectReferenced()
            for partPath in Array(package.partPaths) {
                let norm = OPCPackage.normalizePartPath(partPath)
                let lower = norm.lowercased()
                if prefixes.contains(where: { lower.hasPrefix($0) }), !live.contains(norm) {
                    purgePart(norm, from: &package)
                }
            }
        }
    }

    static func purgePart(_ part: String, from package: inout OPCPackage) {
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

    static func sanitizeTableIdentifier(_ raw: String, fallbackIndex: Int) -> String {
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

    private static let metadataSchemaOrder: [String: Int] = [
        "metadataTypes": 10,
        "metadataStrings": 20,
        "mdxMetadata": 30,
        "futureMetadata": 40,
        "cellMetadata": 50,
        "valueMetadata": 60,
        "extLst": 70
    ]

    private static func makeXLDAPRTypeElement() -> SwiftOfficeCore.XMLElement {
        SwiftOfficeCore.XMLElement("metadataType", [
            ("name", "XLDAPR"),
            ("minSupportedVersion", "120000"),
            ("copy", "1"), ("pasteAll", "1"), ("pasteValues", "1"),
            ("merge", "1"), ("splitFirst", "1"), ("rowColShift", "1"),
            ("clearFormats", "1"), ("clearComments", "1"),
            ("assign", "1"), ("coerce", "1"), ("cellMeta", "1")
        ])
    }

    private static func makeXLDAPRFutureBkElement(prefix: String = "xda") -> SwiftOfficeCore.XMLElement {
        let tag = prefix.isEmpty ? "dynamicArrayProperties" : "\(prefix):dynamicArrayProperties"
        let dynProps = SwiftOfficeCore.XMLElement(tag, [("fDynamic", "1"), ("fCollapsed", "0")])
        let ext = SwiftOfficeCore.XMLElement(
            "ext",
            [("uri", "{bdbb8cdc-fa1e-496e-a857-3c3f30c029c3}")],
            elements: [dynProps]
        )
        return SwiftOfficeCore.XMLElement("bk", elements: [
            SwiftOfficeCore.XMLElement("extLst", elements: [ext])
        ])
    }

    static func resolveOrPlanXLDAPRMetadata(
        existingRoot: SwiftOfficeCore.XMLElement?
    ) -> (cellMetaIndex: Int, mergedDocument: SwiftOfficeCore.XMLDocument) {
        guard var root = existingRoot else {
            let metaType = makeXLDAPRTypeElement()
            let bkFuture = makeXLDAPRFutureBkElement(prefix: "xda")
            let bkCell = SwiftOfficeCore.XMLElement("bk", elements: [
                SwiftOfficeCore.XMLElement("rc", [("t", "1"), ("v", "0")])
            ])
            let fmAttrs = [("name", "XLDAPR"), ("count", "1")]
            let freshRoot = SwiftOfficeCore.XMLElement("metadata", [
                ("xmlns", SpreadsheetXML.namespace),
                ("xmlns:xda", SpreadsheetXML.dynamicArrayNamespace)
            ], elements: [
                SwiftOfficeCore.XMLElement("metadataTypes", [("count", "1")], elements: [metaType]),
                SwiftOfficeCore.XMLElement("futureMetadata", fmAttrs, elements: [bkFuture]),
                SwiftOfficeCore.XMLElement("cellMetadata", [("count", "1")], elements: [bkCell])
            ])
            return (1, SwiftOfficeCore.XMLDocument(root: freshRoot))
        }

        if root[attribute: "xmlns"] == nil {
            root[attribute: "xmlns"] = SpreadsheetXML.namespace
        }
        var xdaPrefix = "xda"
        if let existingDecl = root.attributes.first(where: {
            $0.value == SpreadsheetXML.dynamicArrayNamespace && $0.name.hasPrefix("xmlns:")
        }) {
            xdaPrefix = String(existingDecl.name.dropFirst("xmlns:".count))
        } else if root[attribute: "xmlns:xda"] == nil {
            root[attribute: "xmlns:xda"] = SpreadsheetXML.dynamicArrayNamespace
        }

        let xldaprTypeOneBased = upsertXLDAPRType(in: &root)
        let xldaprFutureZeroBased = upsertXLDAPRFuture(in: &root, xdaPrefix: xdaPrefix)
        let cellMetaOneBased = upsertXLDAPRCellMeta(
            in: &root, typeOneBased: xldaprTypeOneBased, futureZeroBased: xldaprFutureZeroBased
        )
        return (cellMetaOneBased, SwiftOfficeCore.XMLDocument(root: root))
    }

    private static func upsertXLDAPRType(in root: inout SwiftOfficeCore.XMLElement) -> Int {
        var typeNodes = root.firstChild(localName: "metadataTypes")?.children(localName: "metadataType") ?? []
        let typeOneBased: Int
        if let existingIdx = typeNodes.firstIndex(where: { $0[attribute: "name"] == "XLDAPR" }) {
            typeOneBased = existingIdx + 1
        } else {
            typeNodes.append(makeXLDAPRTypeElement())
            typeOneBased = typeNodes.count
        }
        let mtNode = SwiftOfficeCore.XMLElement(
            "metadataTypes", [("count", String(typeNodes.count))], elements: typeNodes
        )
        root.replaceOrderedChild("metadataTypes", with: mtNode, order: metadataSchemaOrder)
        return typeOneBased
    }

    private static func upsertXLDAPRFuture(in root: inout SwiftOfficeCore.XMLElement, xdaPrefix: String) -> Int {
        var futureBlocks = root.children(localName: "futureMetadata")
        let futureZeroBased: Int
        if let fmIdx = futureBlocks.firstIndex(where: { $0[attribute: "name"] == "XLDAPR" }) {
            var bks = futureBlocks[fmIdx].children(localName: "bk")
            if let bkIdx = bks.firstIndex(where: { bk in
                bk.firstChild(localName: "extLst")?.children(localName: "ext").contains {
                    $0.firstChild(localName: "dynamicArrayProperties") != nil
                } ?? false
            }) {
                futureZeroBased = bkIdx
            } else {
                bks.append(makeXLDAPRFutureBkElement(prefix: xdaPrefix))
                futureZeroBased = bks.count - 1
            }
            futureBlocks[fmIdx][attribute: "count"] = String(bks.count)
            futureBlocks[fmIdx].children = bks.map(XMLChild.element)
        } else {
            let fm = SwiftOfficeCore.XMLElement(
                "futureMetadata",
                [("name", "XLDAPR"), ("count", "1")],
                elements: [makeXLDAPRFutureBkElement(prefix: xdaPrefix)]
            )
            futureBlocks.append(fm)
            futureZeroBased = 0
        }
        root.replaceAllOrderedChildren("futureMetadata", with: futureBlocks, order: metadataSchemaOrder)
        return futureZeroBased
    }

    private static func upsertXLDAPRCellMeta(
        in root: inout SwiftOfficeCore.XMLElement,
        typeOneBased: Int,
        futureZeroBased: Int
    ) -> Int {
        let tStr = String(typeOneBased)
        let vStr = String(futureZeroBased)
        var cellMetaBks = root.firstChild(localName: "cellMetadata")?.children(localName: "bk") ?? []
        let cellMetaOneBased: Int
        if let existingBk = cellMetaBks.firstIndex(where: { bk in
            bk.children(localName: "rc").contains {
                $0[attribute: "t"] == tStr && $0[attribute: "v"] == vStr
            }
        }) {
            cellMetaOneBased = existingBk + 1
        } else {
            cellMetaBks.append(SwiftOfficeCore.XMLElement("bk", elements: [
                SwiftOfficeCore.XMLElement("rc", [("t", tStr), ("v", vStr)])
            ]))
            cellMetaOneBased = cellMetaBks.count
        }
        let cmNode = SwiftOfficeCore.XMLElement(
            "cellMetadata", [("count", String(cellMetaBks.count))], elements: cellMetaBks
        )
        root.replaceOrderedChild("cellMetadata", with: cmNode, order: metadataSchemaOrder)
        return cellMetaOneBased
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
