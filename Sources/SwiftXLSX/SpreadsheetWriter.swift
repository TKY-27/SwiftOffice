import Foundation
import SwiftOfficeCore
import SwiftOfficeRender

/// Reserve the original package before pruning. Even a dangling link or content-type override owns its target.
struct SpreadsheetPartPaths {
    private var occupied = Set<String>()

    init(_ package: OPCPackage) {
        for path in package.partPaths { occupied.insert(OPCPackage.canonicalKey(path)) }
        for path in package.overrideContentTypes.keys {
            occupied.insert(OPCPackage.canonicalKey(OPCPackage.normalizePartPath(path)))
        }
        for (source, links) in package.relationshipsByPart {
            occupied.insert(OPCPackage.canonicalKey(source))
            for link in links {
                if let path = OPCPackage.resolveInternalTarget(of: link, relativeTo: source) {
                    occupied.insert(OPCPackage.canonicalKey(path))
                }
            }
        }
    }

    func contains(_ path: String) -> Bool { occupied.contains(OPCPackage.canonicalKey(path)) }

    func available(_ stem: String) -> String {
        var path = stem + ".xml"
        var suffix = 2
        while contains(path) {
            path = stem + String(suffix) + ".xml"
            suffix += 1
        }
        return path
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

    private struct WorkbookTabLayout {
        let nodes: [SwiftOfficeCore.XMLElement]
        /// `localSheetId` of `sheets[i]` once preserved tabs are interleaved.
        let tabIndexBySheet: [Int]
    }

    /// The workbook as a file of the type in `variant`. A password encrypts it; an empty one throws
    /// `OfficeError.invalidArgument`.
    ///
    /// Formulas are saved with the results that they have, and Excel recalculates a changed workbook when it opens it.
    /// An error value that Excel does not know becomes `#VALUE!`, and table headers are saved as unique text.
    ///
    /// Throws `OfficeError` for content that Excel cannot hold. `validate()` finds bad colors and sheet names
    /// before, but not numbers that are not finite, text over 32,767 characters, empty formulas, or column widths, row
    /// heights, font sizes and text rotations out of range.
    public func data(password: String? = nil) throws -> Data {
        let limits = source?.limits ?? .standard
        return try OOXMLCrypto.protect(data(isReproducible: true, limits: limits), password: password, limits: limits)
    }

    public func data(password: String? = nil, conformance: OOXMLConformance) throws -> Data {
        let limits = source?.limits ?? .standard
        let bytes = try data(isReproducible: true, limits: limits, conformance: conformance)
        return try OOXMLCrypto.protect(bytes, password: password, limits: limits)
    }

    package func data(isReproducible: Bool, limits: SecurityLimits, conformance: OOXMLConformance? = nil) throws -> Data {
        var package = try source?.packageWithRenamedSheets(limits: limits) ?? OPCPackage()
        var prepared = withResolvedColors()
        try prepared.resolveChartRanges(limits: limits)
        prepared.keepSourceWithOriginals()
        try prepared.applyChartEdits(to: &package)
        var strict = conformance == .strict
        if conformance == .preserve { strict = try package.isStrict(limits: limits) }
        try prepared.writeParts(&package, limits: limits)
        if conformance != nil { try package.translateStrictAddresses(limits: limits, toStrict: strict) }
        return try package.serialize(isReproducible: isReproducible, limits: limits)
    }

    /// Copies of a sheet come from the same part, which only one of them can keep: the sheet that still has the name, or the
    /// first one. The others, and sheets of other files, are written like new sheets.
    private mutating func keepSourceWithOriginals() {
        for index in sheets.indices where source?.path(of: sheets[index]) == nil { sheets[index].sourcePath = nil }
        guard let source else { return }
        let owners = Dictionary(grouping: sheets.indices.filter { sheets[$0].sourcePath != nil }) { sheets[$0].sourcePath ?? "" }
        for (path, copies) in owners where copies.count > 1 {
            let name = source.originals[path].map { source.renames.name($0.name) }
            let original = copies.first { sheets[$0].name == name } ?? copies[0]
            for index in copies where index != original { sheets[index].sourcePath = nil }
        }
        for index in sheets.indices where sheets[index].sourcePath == nil {
            sheets[index].preservedDrawingAnchors.removeAll(where: \.belongsToControl)
            // The parts of this file are in the package that is written, where names of sheets are up to date.
            if sheets[index].home === source.home { sheets[index].home = nil }
        }
    }

    private func writeParts(_ package: inout OPCPackage, limits: SecurityLimits) throws {
        let unchanged = hasSourceContents && properties == source?.originalProperties && variant == source?.originalVariant
        if !unchanged || source?.renames.isEmpty == false { try validateWorkbook() }
        if unchanged { return }
        let path = source?.workbookPath ?? "/xl/workbook.xml"
        var root = try prepareWorkbookRoot(workbookPath: path, limits: limits, into: &package)

        let wbOrder = SpreadsheetSchemaOrder.workbook
        let reserved = SpreadsheetPartPaths(package)
        let sheetMap = pruneRemovedSheetsAndCalcChain(workbookPath: path, root: root, package: &package)

        let stylePath = source?.stylePath ?? reserved.available("/xl/styles")
        if source?.stylePath == nil
            && !package.relationships(for: path).contains(where: { $0.type.hasSuffix("/styles") }) {
            package.addRelationship(
                from: path,
                type: OPCNamespaces.relationships + "/styles",
                target: OPCPackage.relativeTarget(to: stylePath, from: path)
            )
        }
        var themePalette = source?.themePalette ?? SpreadsheetStyles.defaultThemePalette
        if source == nil {
            // Charts name the colours of the theme. Without this part every application would use its own.
            let themePath = "/xl/theme/theme1.xml"
            package.addRelationship(
                from: path, type: OPCNamespaces.relationships + "/theme", target: OPCPackage.relativeTarget(to: themePath, from: path)
            )
            let theme = importedAppearance?.theme ?? WorkbookAppearance().theme
            let document = ThemePart.document(theme)
            themePalette = SpreadsheetStyles.parseThemePalette(document.root)
            try package.setXMLPart(themePath, contentType: ThemePart.contentType, document: document)
        }
        let styleRoot = try package.xmlPart(stylePath, limits: limits)?.root.withDefaultNamespace()
        var styles = SpreadsheetStyles(styleRoot, themePalette: themePalette, home: source?.home)

        let hasPreservedNonWorksheetTabs = source?.tabs.contains {
            if case .preserved = $0 { return true }
            return false
        } ?? false
        let sstPath = source?.sharedStringsPath ?? reserved.available("/xl/sharedStrings")
        var sourceStrings: [SwiftOfficeCore.XMLElement] = []
        let sstRoot = try SpreadsheetXML.forEachSharedString(package, sstPath, limits) { sourceStrings.append($0) }
        let untouched = sheets.filter { sheet in
            guard let source, source.epoch1904 == uses1904DateSystem, let path = sheet.sourcePath,
                  let rid = sheetMap.originalRIDs[OPCPackage.canonicalPartKey(path)], sheetMap.oldNodes[rid] != nil,
                  let original = source.original(of: sheet) else { return false }
            return sheet.isUnchanged(from: original)
        }
        var sst = SharedStringTable(
            sourceStrings, root: sstRoot, preservedSheets: untouched, preserveSourceOrder: hasPreservedNonWorksheetTabs
        )
        let metadataPath = source?.metadataPath ?? reserved.available("/xl/metadata")
        let existingMetaRoot = try package.xmlPart(metadataPath, limits: limits)?.root.withDefaultNamespace()
        let richErrors = RichErrorWriter(metadata: existingMetaRoot)
        var plannedMetadata = Self.resolveOrPlanXLDAPRMetadata(existingRoot: existingMetaRoot)

        let written = try writeAllWorksheets(
            workbookPath: path,
            sheetMap: sheetMap, reserved: reserved, untouched: Set(untouched.compactMap(\.sourcePath).map(OPCPackage.canonicalPartKey)),
            cellMetaIndex: plannedMetadata.cellMetaIndex,
            richErrors: richErrors,
            limits: limits,
            package: &package,
            styles: &styles,
            sst: &sst
        )
        let tabs = interleavePreservedTabs(worksheetNodes: written.sheetNodes)
        Self.updateActiveTab(in: &root, tabs: tabs.nodes)
        root.replaceOrderedChild(
            "sheets",
            with: SwiftOfficeCore.XMLElement("sheets", elements: tabs.nodes),
            order: wbOrder
        )
        root.replaceOrderedChild("definedNames", with: buildDefinedNamesElement(tabs: tabs), order: wbOrder)

        var calc = root.firstChild(localName: "calcPr") ?? SwiftOfficeCore.XMLElement("calcPr")
        calc[attribute: "fullCalcOnLoad"] = "1"
        if precisionAsShown { calc[attribute: "fullPrecision"] = "0" }
        if let iteration, source == nil {
            calc[attribute: "iterate"] = "1"
            calc[attribute: "iterateCount"] = String(iteration.maxIterations)
            calc[attribute: "iterateDelta"] = String(iteration.maxChange)
        }
        root.replaceOrderedChild("calcPr", with: calc, order: wbOrder)

        try richErrors.write(to: &package, workbook: path, metadata: &plannedMetadata.mergedDocument.root, limits: limits)
        try finalizeWorkbookParts(
            workbookPath: path,
            root: &root,
            usedPaths: written.usedPaths,
            metadataPath: metadataPath,
            metadataDocument: plannedMetadata.mergedDocument,
            wroteDynamicArrayMetadata: written.wroteDynamicArrayMetadata || !richErrors.isEmpty,
            sstPath: sstPath,
            sst: sst,
            stylePath: stylePath,
            styles: styles,
            limits: limits,
            into: &package
        )
    }

    /// The view names the open sheet by its position, which changes when sheets are moved or deleted. `root` still has the
    /// old list of sheets.
    private static func updateActiveTab(in root: inout SwiftOfficeCore.XMLElement, tabs: [SwiftOfficeCore.XMLElement]) {
        let old = root.firstChild(localName: "sheets")?.children(localName: "sheet").map { $0[attribute: "sheetId"] } ?? []
        let new = tabs.map { $0[attribute: "sheetId"] }
        guard old != new, var views = root.firstChild(localName: "bookViews") else { return }
        func position(of index: Int) -> Int {
            if old.indices.contains(index), let id = old[index], let moved = new.firstIndex(of: id) { return moved }
            let visible = tabs.indices.filter { tabs[$0][attribute: "state"] ?? "visible" == "visible" }
            return visible.last { $0 <= index } ?? visible.first ?? 0
        }
        for child in views.children.indices {
            guard case .element(var view) = views.children[child], view.localName == "workbookView" else { continue }
            for name in ["activeTab", "firstSheet"] {
                guard let index = view[attribute: name].flatMap({ Int($0) }) else { continue }
                view[attribute: name] = String(position(of: index))
            }
            views.children[child] = .element(view)
        }
        root.replaceOrderedChild("bookViews", with: views, order: SpreadsheetSchemaOrder.workbook)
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
        let retained = Set(sheets.compactMap(\.sourcePath).map(OPCPackage.canonicalPartKey))
        var removed = Set<String>()
        for rel in package.relationships(for: workbookPath)
        where !rel.isExternal && rel.type.hasSuffix("/worksheet") {
            let part = OPCPackage.resolveTarget(rel.target, relativeTo: workbookPath)
            let key = OPCPackage.canonicalPartKey(part)
            if !retained.contains(key) {
                Self.purgePart(part, from: &package)
                removed.insert(rel.id)
            } else if oldNodes[rel.id] != nil {
                originalRIDs[key] = rel.id
            } else {
                // An unused relationship can point at the same part as a live tab.
                removed.insert(rel.id)
            }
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
        sheetMap: RetainedWorksheetMap, reserved: SpreadsheetPartPaths, untouched: Set<String>,
        cellMetaIndex: Int,
        richErrors: RichErrorWriter,
        limits: SecurityLimits,
        package: inout OPCPackage,
        styles: inout SpreadsheetStyles,
        sst: inout SharedStringTable
    ) throws -> WrittenWorksheetsResult {
        var nodes = [SwiftOfficeCore.XMLElement]()
        var usedIDs = sheetMap.usedIDs
        var nextID = 1
        var usedPaths = Set<String>()

        var nextTableFileID = 1
        var (usedTableNumericIDs, usedTableNamesLower) = prepareInitialTableIDState(
            in: package, limits: limits
        )
        var nextMediaID = 1
        var nextChartID = 1
        var nextDrawingID = 1
        var nextCommentsID = 1
        var wroteDynamicArrayMetadata = false
        let formulas = DynamicFormulas(book: self)

        for sheet in sheets {
            var node: SwiftOfficeCore.XMLElement
            let part: String
            let originalSheet: Worksheet?
            if let original = sheet.sourcePath, let rid = sheetMap.originalRIDs[OPCPackage.canonicalPartKey(original)],
               let old = sheetMap.oldNodes[rid], !usedPaths.contains(OPCPackage.canonicalPartKey(original)) {
                node = old
                part = original
                originalSheet = source?.original(of: sheet)
            } else {
                originalSheet = nil
                while usedIDs.contains(nextID) || reserved.contains("/xl/worksheets/sheet\(nextID).xml") {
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
            usedPaths.insert(OPCPackage.canonicalPartKey(part))
            node[attribute: "name"] = sheet.name
            node[attribute: "state"] = sheet.isHidden ? sheet.visibility.rawValue : nil
            nodes.append(node)

            if originalSheet != nil, untouched.contains(OPCPackage.canonicalPartKey(part)) { continue }
            var hasSheetDynamicArray = false
            let payload = try sheet.writeWorksheetParts(
                part: part,
                original: originalSheet, reserved: reserved,
                package: &package,
                styles: &styles,
                sst: &sst,
                epoch1904: uses1904DateSystem,
                sameEpoch: source?.epoch1904 == uses1904DateSystem,
                externalLinks: externalLinkCount,
                limits: limits,
                dynamicArrayCellMetaIndex: cellMetaIndex,
                richErrors: richErrors,
                nextTableFileID: &nextTableFileID,
                usedTableNumericIDs: &usedTableNumericIDs,
                usedTableNamesLower: &usedTableNamesLower,
                nextMediaID: &nextMediaID,
                nextChartID: &nextChartID,
                nextDrawingID: &nextDrawingID,
                nextCommentsID: &nextCommentsID,
                formulas: formulas.on(sheet.name),
                hasDynamicArray: &hasSheetDynamicArray
            )
            if hasSheetDynamicArray { wroteDynamicArrayMetadata = true }
            package.setEntryPayload(payload, for: part, contentType: SpreadsheetXML.content + "worksheet+xml")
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
    ) -> (usedNumericIDs: Set<Int>, usedNamesLower: Set<String>) {
        let usedTableNumericIDs = Self.collectExistingTableIDs(in: package, limits: limits)
        var usedTableNamesLower = Set<String>()
        for (sIdx, s) in sheets.enumerated() {
            // Tables that are written again bring their names themselves.
            guard let path = s.sourcePath, let original = source?.originals[path], !s.rewritesTables(of: original) else { continue }
            for t in s.tables {
                usedTableNamesLower.insert(
                    Self.sanitizeTableIdentifier(t.name, fallbackIndex: sIdx + 1).lowercased()
                )
            }
        }
        return (usedTableNumericIDs, usedTableNamesLower)
    }

    /// Interleaved tab names in final `<sheets>` order (including preserved chartsheets/dialogsheets/macrosheets).
    package var interleavedLogicalTabNames: [String] {
        var anchored: [String?: [String]] = [:]
        let retained = Set(sheets.compactMap(\.sourcePath))
        var anchor: String?
        for tab in source?.tabs ?? [] {
            switch tab {
            case .worksheet(let path):
                if retained.contains(path) { anchor = path }
            case .preserved(let node):
                anchored[anchor, default: []].append(node[attribute: "name"] ?? "")
            }
        }
        var names = anchored.removeValue(forKey: nil) ?? []
        names.reserveCapacity(sheets.count + 4)
        for sheet in sheets {
            names.append(sheet.name)
            if let path = sheet.sourcePath, let following = anchored.removeValue(forKey: path) {
                names.append(contentsOf: following)
            }
        }
        return names
    }

    package func logicalTabNumber(forWorksheetIndex index: Int) -> Int {
        guard sheets.indices.contains(index) else { return index + 1 }
        var anchored: [String?: Int] = [:]
        let retained = Set(sheets.compactMap(\.sourcePath))
        var anchor: String?
        for tab in source?.tabs ?? [] {
            switch tab {
            case .worksheet(let path):
                if retained.contains(path) { anchor = path }
            case .preserved:
                anchored[anchor, default: 0] += 1
            }
        }
        var tabPos = (anchored.removeValue(forKey: nil) ?? 0) + 1
        for idx in 0..<index {
            tabPos += 1
            if let path = sheets[idx].sourcePath, let following = anchored.removeValue(forKey: path) {
                tabPos += following
            }
        }
        return tabPos
    }

    package func logicalTabNumber(named targetName: String) -> Int? {
        let trimmed = targetName.trimmingCharacters(in: .whitespacesAndNewlines)
        for (idx, name) in interleavedLogicalTabNames.enumerated()
        where name.caseInsensitiveCompare(trimmed) == .orderedSame {
            return idx + 1
        }
        return nil
    }

    /// Final `<sheets>` children: the current worksheets, with every preserved chartsheet, dialogsheet or
    /// macrosheet tab re-inserted right after the retained worksheet that preceded it in the source.
    private func interleavePreservedTabs(worksheetNodes: [SwiftOfficeCore.XMLElement]) -> WorkbookTabLayout {
        var anchored: [String?: [SwiftOfficeCore.XMLElement]] = [:]
        let retained = Set(sheets.compactMap(\.sourcePath))
        var anchor: String?
        for tab in source?.tabs ?? [] {
            switch tab {
            case .worksheet(let path): if retained.contains(path) { anchor = path }
            case .preserved(let node): anchored[anchor, default: []].append(node)
            }
        }
        var nodes = anchored.removeValue(forKey: nil) ?? []
        var tabIndexBySheet: [Int] = []
        tabIndexBySheet.reserveCapacity(sheets.count)
        for (sheet, node) in zip(sheets, worksheetNodes) {
            tabIndexBySheet.append(nodes.count)
            nodes.append(node)
            if let path = sheet.sourcePath, let following = anchored.removeValue(forKey: path) {
                nodes.append(contentsOf: following)
            }
        }
        return WorkbookTabLayout(nodes: nodes, tabIndexBySheet: tabIndexBySheet)
    }

    private func buildDefinedNamesElement(tabs: WorkbookTabLayout) -> SwiftOfficeCore.XMLElement? {
        var definedNameElements: [SwiftOfficeCore.XMLElement] = []
        func add(_ element: SwiftOfficeCore.XMLElement, tab: Int?) {
            var element = element
            element[attribute: "localSheetId"] = tab.map { String($0) }
            definedNameElements.append(element)
        }
        for entry in source?.chartSheetNames ?? [] {
            let tab = tabs.nodes.firstIndex { ($0[attribute: "name"] ?? "").caseInsensitiveCompare(entry.sheetName) == .orderedSame }
            if let tab { add(entry.element, tab: tab) }
        }
        for element in keptNames { add(element, tab: nil) }
        for (sheet, tab) in zip(sheets, tabs.tabIndexBySheet) {
            for element in sheet.keptNames { add(element, tab: tab) }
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
            let tabIdx = tabs.tabIndexBySheet[sheetIdx]
            let origSheetLower = (sheet.sourcePath.flatMap { source?.originals[$0]?.name } ?? sheet.name).lowercased()
            for key in sheet.definedNames.keys.sorted() {
                if let expr = sheet.definedNames[key], !expr.isEmpty {
                    let clean = expr.hasPrefix("=") ? String(expr.dropFirst()) : expr
                    let xmlExpr = ExcelNameNormalizer.qualifyFormulaForXML(clean)
                    let lookupKey = DefinedNameKey(sheetNameLower: origSheetLower, nameLower: key.lowercased())
                    if var preserved = source?.preservedDefinedNameElements[lookupKey] {
                        preserved[attribute: "name"] = key
                        preserved[attribute: "localSheetId"] = String(tabIdx)
                        preserved.children = [.text(xmlExpr)]
                        definedNameElements.append(preserved)
                    } else {
                        definedNameElements.append(
                            SwiftOfficeCore.XMLElement(
                                "definedName",
                                [("name", key), ("localSheetId", String(tabIdx))],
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

    /// Whether every sheet, name and pivot is still as read, so the source workbook part describes them.
    private var hasSourceContents: Bool {
        guard let source, !forcePivotPartRebuild,
              source.originalPivots.map(\.model) == pivotTables, !source.originalPivots.contains(where: \.isStale),
              uses1904DateSystem == source.epoch1904, definedNames.isExactly(source.originalNames) else { return false }
        let paths = source.tabs.compactMap { tab -> String? in
            if case .worksheet(let path) = tab { return path }
            return nil
        }
        guard paths.count == sheets.count else { return false }
        return zip(paths, sheets).allSatisfy { path, sheet in
            guard sheet.sourcePath == path, var original = source.originals[path] else { return false }
            if !source.renames.isEmpty { original.name = source.renames.name(original.name) }
            return sheet.isUnchanged(from: original)
        }
    }

    private func pivotKey(_ link: OPCRelationship, from part: String) -> String {
        OPCPackage.canonicalPartKey(OPCPackage.resolveTarget(link.target, relativeTo: part))
    }

    private func updatePivotParts(
        root: inout SwiftOfficeCore.XMLElement, workbookPath: String, usedPaths: Set<String>, package: inout OPCPackage
    ) -> [PivotTable] {
        if forcePivotPartRebuild {
            // Sanitization must also discard unmodeled and orphaned caches.
            for part in package.partPaths {
                let lower = part.lowercased()
                if lower.hasPrefix("/xl/pivottables/") || lower.hasPrefix("/xl/pivotcache/") { package.removePart(part) }
            }
            package.relationshipsByPart[workbookPath]?.removeAll { $0.type.hasSuffix("/pivotCacheDefinition") }
            for path in usedPaths { package.relationshipsByPart[path]?.removeAll { $0.type.hasSuffix("/pivotTable") } }
            root.replaceOrderedChild("pivotCaches", with: nil, order: SpreadsheetSchemaOrder.workbook)
            return pivotTables
        }
        guard let source else { return pivotTables }
        // A deleted worksheet can also own pivots with an external or otherwise unmodelled source.
        var deleted = Set<String>()
        for sheet in source.originals.keys where !usedPaths.contains(OPCPackage.canonicalPartKey(sheet)) {
            for link in source.package.relationships(for: sheet) where !link.isExternal && link.type.hasSuffix("/pivotTable") {
                let path = pivotKey(link, from: sheet)
                if path.hasPrefix("/xl/pivottables/") { deleted.insert(path) }
            }
        }
        if !deleted.isEmpty {
            for sheet in usedPaths {
                for link in package.relationships(for: sheet) where !link.isExternal && link.type.hasSuffix("/pivotTable") {
                    deleted.remove(pivotKey(link, from: sheet))
                }
            }
        }
        guard !source.originalPivots.isEmpty || !deleted.isEmpty else { return pivotTables }
        var available = Dictionary(grouping: source.originalPivots.filter { !$0.isStale }, by: \.model)
        let deletedModels = Set(source.originalPivots.filter { deleted.contains($0.path) }.map(\.model))
        let pending = pivotTables.filter { pivot in
            if deletedModels.contains(pivot) { return false }
            return available[pivot]?.popLast() == nil
        }
        let removed = available.values.flatMap { $0 } + source.originalPivots.filter(\.isStale)
        let paths = deleted.union(removed.map(\.path))
        guard !paths.isEmpty else { return pending }
        var cachesToCheck = Set<String>(), retainedCaches = Set<String>()
        for (path, cache) in source.pivotCaches {
            if paths.contains(path) { cachesToCheck.insert(cache) } else { retainedCaches.insert(cache) }
        }
        for path in deleted {
            for link in package.relationships(for: path) where !link.isExternal && link.type.hasSuffix("/pivotCacheDefinition") {
                let cache = pivotKey(link, from: path)
                if cache.hasPrefix("/xl/pivotcache/") { cachesToCheck.insert(cache) }
            }
        }
        for path in paths { package.removePart(path) }
        for sheet in usedPaths {
            package.relationshipsByPart[sheet]?.removeAll {
                !$0.isExternal && $0.type.hasSuffix("/pivotTable")
                    && paths.contains(pivotKey($0, from: sheet))
            }
        }
        prunePivotCaches(cachesToCheck, retaining: retainedCaches, root: &root, workbookPath: workbookPath, package: &package)
        return pending
    }

    private func prunePivotCaches(
        _ cachesToCheck: Set<String>, retaining retained: Set<String>, root: inout SwiftOfficeCore.XMLElement,
        workbookPath: String, package: inout OPCPackage
    ) {
        // A cache may serve other pivots, including ones the reader could not model.
        var retainedCaches = retained
        let bookKey = OPCPackage.canonicalPartKey(workbookPath)
        for (path, links) in package.relationshipsByPart {
            let isWorkbook = OPCPackage.canonicalPartKey(path) == bookKey
            for link in links where !link.isExternal {
                if isWorkbook && link.type.hasSuffix("/pivotCacheDefinition") { continue }
                let target = pivotKey(link, from: path)
                if cachesToCheck.contains(target) { retainedCaches.insert(target) }
            }
        }
        let obsolete = cachesToCheck.subtracting(retainedCaches)
        var ids = Set<String>()
        for link in package.relationships(for: workbookPath)
        where !link.isExternal && link.type.hasSuffix("/pivotCacheDefinition")
            && obsolete.contains(pivotKey(link, from: workbookPath)) {
            ids.insert(link.id)
        }
        package.relationshipsByPart[workbookPath]?.removeAll { ids.contains($0.id) }
        var records = Set<String>()
        for path in obsolete {
            for link in package.relationships(for: path) where !link.isExternal && link.type.hasSuffix("/pivotCacheRecords") {
                let target = pivotKey(link, from: path)
                if target.hasPrefix("/xl/pivotcache/") { records.insert(target) }
            }
            package.removePart(path)
        }
        if !records.isEmpty {
            for (path, links) in package.relationshipsByPart {
                for link in links where !link.isExternal { records.remove(pivotKey(link, from: path)) }
            }
            for path in records { package.removePart(path) }
        }
        if var caches = root.firstChild(localName: "pivotCaches") {
            caches.children.removeAll {
                guard case .element(let element) = $0, let id = element.attribute(localName: "id") else { return false }
                return ids.contains(id)
            }
            root.replaceOrderedChild("pivotCaches", with: caches.elementChildren.isEmpty ? nil : caches,
                                     order: SpreadsheetSchemaOrder.workbook)
        }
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
        limits: SecurityLimits,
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
        } else if source?.sharedStringsPath != nil {
            Self.purgePart(sstPath, from: &package)
            package.relationshipsByPart[normWorkbookPath]?.removeAll { $0.type.hasSuffix("/sharedStrings") }
        }

        let mainContentType = variant.baseFormat == .spreadsheet
            ? variant.mainContentType
            : (SpreadsheetXML.content + "sheet.main+xml")
        let pending = updatePivotParts(root: &root, workbookPath: normWorkbookPath, usedPaths: usedPaths, package: &package)
        if !hasSourceContents {
            try package.setXMLPart(
                workbookPath,
                contentType: mainContentType,
                document: SwiftOfficeCore.XMLDocument(root: root)
            )
        } else {
            package.overrideContentTypes[normWorkbookPath] = mainContentType
        }
        if !pending.isEmpty {
            try PivotTableEngine.serializeParts(for: pending, workbook: self, into: &package, limits: limits)
        }
        try package.setXMLPart(
            stylePath,
            contentType: SpreadsheetXML.content + "styles+xml",
            document: styles.document()
        )
        if let src = source, shouldGarbageCollectOrphanParts(source: src, usedPaths: usedPaths) {
            Self.garbageCollectUnreferencedParts(in: &package)
        }
        package.removeMacros(savingAs: variant)
        if source?.originalVariant.isMacroEnabled == true, !variant.isMacroEnabled,
           package.containsMacroPayloadPartsOrRelationships() {
            throw OfficeError.unsupportedConversion(
                "Excel 4 macro sheets cannot be saved as .\(variant.rawValue). Use a macro-enabled type."
            )
        }
    }

    /// How many other workbooks this one has links to.
    package var externalLinkCount: Int {
        source.map { $0.package.relationships(for: $0.workbookPath).filter { $0.type.hasSuffix("/externalLink") }.count } ?? 0
    }

    private func shouldGarbageCollectOrphanParts(source src: SpreadsheetSource, usedPaths: Set<String>) -> Bool {
        if src.originals.keys.contains(where: { !usedPaths.contains(OPCPackage.canonicalPartKey($0)) }) {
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
                    refs.insert(OPCPackage.canonicalKey(OPCPackage.normalizePartPath(target)))
                }
            }
            return refs
        }
        let stagePrefixes: [[String]] = [
            ["/xl/drawings/", "/xl/comments", "/xl/tables/"],
            ["/xl/charts/", "/xl/diagrams/"],
            ["/xl/media/"]
        ]
        for prefixes in stagePrefixes {
            let live = collectReferenced()
            for partPath in Array(package.partPaths) {
                let norm = OPCPackage.normalizePartPath(partPath)
                let lower = norm.lowercased()
                if prefixes.contains(where: { lower.hasPrefix($0) }), !live.contains(OPCPackage.canonicalKey(norm)) {
                    purgePart(norm, from: &package)
                }
            }
        }
    }

    static func purgePart(_ part: String, from package: inout OPCPackage) {
        let norm = OPCPackage.normalizePartPath(part)
        // An address outside the file resolves to the package itself, whose relationships must stay.
        guard norm != "/" else { return }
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

    package static func sanitizeTableIdentifier(_ raw: String, fallbackIndex: Int) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        var chars: [Character] = []
        chars.reserveCapacity(trimmed.count + 2)
        for ch in trimmed {
            if ch.isLetter || ch.isNumber || ch == "_" || ch == "." || ch == "\\" && chars.isEmpty {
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
        if isReadAsCell(candidate) {
            candidate = "_" + candidate
        }
        if candidate.count > 250 {
            candidate = String(candidate.prefix(250))
        }
        return candidate
    }

    static let metadataSchemaOrder: [String: Int] = [
        "metadataTypes": 10,
        "metadataStrings": 20,
        "mdxMetadata": 30,
        "futureMetadata": 40,
        "cellMetadata": 50,
        "valueMetadata": 60,
        "extLst": 70
    ]

    static func makeXLDAPRTypeElement() -> SwiftOfficeCore.XMLElement {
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
        let issues = nonCellFormulaIssues()
        if !issues.isEmpty { throw OfficeError.invalidContent(ValidationReport(issues: issues)) }
        guard sheets.contains(where: { !$0.isHidden }) || source?.tabs.contains(where: \.isVisibleSheet) == true else {
            throw OfficeError.invalidWorkbook("At least one visible worksheet is required")
        }
        var names = Set<String>()
        for (index, sheet) in sheets.enumerated() {
            var issues = sheet.invalidColor(sheetIndex: index).map { [$0] } ?? []
            let original = sheet.sourcePath.flatMap { source?.originals[$0] }, location = DocumentLocation.sheet(index, name: sheet.name)
            Self.validateSheetSizes(on: sheet, original: original, sheetLoc: location, into: &issues)
            if sheet.mergedRanges != original?.mergedRanges { Self.validateMerges(on: sheet, sheetLoc: location, into: &issues) }
            guard issues.isEmpty else { throw OfficeError.invalidContent(ValidationReport(issues: issues)) }
            let name = sheet.name
            guard SheetName(name, imported: original?.name == name).valid,
                  names.insert(name.lowercased()).inserted else { throw OfficeError.invalidSheetName(name) }
        }
        for tab in source?.tabs ?? [] {
            guard case .preserved(let node) = tab, let pName = node[attribute: "name"] else { continue }
            guard SheetName(pName, imported: true).valid,
                  names.insert(pName.lowercased()).inserted else { throw OfficeError.invalidSheetName(pName) }
        }
        let tooLong = invalidLengths()
        guard tooLong.isEmpty else { throw OfficeError.invalidContent(ValidationReport(issues: tooLong)) }
        if let invalid = invalidNames().first {
            throw OfficeError.invalidWorkbook("Excel does not accept the defined name '\(invalid.name)'")
        }
    }
}
