import Foundation
import SwiftOfficeCore

private typealias XMLElement = SwiftOfficeCore.XMLElement

extension FormulaLexer {
    /// Keep spelling, whitespace and operators outside the sheet qualifiers, even for functions we cannot evaluate.
    static func mapReferences(
        in formula: String, tables: Bool = false,
        table: (String?, String) -> String? = { _, _ in nil }, sheet rename: (String) -> String?
    ) -> String {
        guard tables || formula.contains("!") else { return formula }
        let chars = Array(formula)
        var start = 0, index = 0, depth = 0
        var result = ""
        var external = false
        while index < chars.count {
            if chars[index].isWhitespace { index += 1; continue }
            guard let (token, next) = try? scanNextToken(
                chars, from: index, braceDepth: &depth, prevCanEndRef: false, leadingWS: false
            ) else {
                // Never search inside an unterminated literal or structured reference.
                if "\"'[".contains(chars[index]) { break }
                index += 1
                continue
            }
            defer { index = next }
            let externalTarget = external
            external = false
            if tables && !externalTarget {
                let updated: String?
                switch token {
                case .structuredRef(let ref):
                    updated = table(ref.tableName, String(chars[index..<next]))
                case .identifier:
                    let word = String(chars[index..<next])
                    updated = table(word, word)
                default: updated = nil
                }
                if let updated {
                    result += String(chars[start..<index]) + updated
                    start = next
                    continue
                }
            }
            guard case .sheetPrefix(let prefix) = token else { continue }
            let replacement: SheetQualifier
            switch prefix {
            case .single(let name):
                external = name.contains("[")
                guard !external, let updated = rename(name) else { continue }
                replacement = .single(updated)
            case .range(let first, let last):
                guard !first.contains("["), !last.contains("[") else { continue }
                let a = rename(first), b = rename(last)
                guard a != nil || b != nil else { continue }
                replacement = .range(start: a ?? first, end: b ?? last)
            }
            result += String(chars[start..<index]) + ExcelNameNormalizer.formatSheetPrefix(replacement)
            start = next
        }
        guard start != 0 else { return formula }
        return result + String(chars[start...])
    }
}

struct SheetRenames {
    var names: [String: String] = [:]
    var tables: [String: TableRename] = [:]
    var isEmpty: Bool { names.isEmpty && tables.isEmpty }

    /// Reserve existing names first, even if the copy was inserted before its original.
    static func nameCopiedTables(in sheets: inout [Worksheet], existing: Set<String>, names: [String: String]) {
        let incoming = sheets.indices.filter { !sheets[$0].tables.isEmpty && !existing.contains(sheets[$0].name) }
        guard !incoming.isEmpty else { return }
        var reserved = Set(names.keys.map { $0.lowercased() })
        var owners = [String: Int]()
        for index in sheets.indices {
            for table in sheets[index].tables {
                let key = table.name.lowercased()
                reserved.insert(key)
                if existing.contains(sheets[index].name) { owners[key] = index }
            }
        }
        for index in incoming.filter({ sheets[$0].previousName == nil }) + incoming.filter({ sheets[$0].previousName != nil }) {
            for i in sheets[index].tables.indices {
                let name = sheets[index].tables[i].name
                let key = name.lowercased()
                guard let owner = owners[key], owner != index else { owners[key] = index; continue }
                let base = Workbook.sanitizeTableIdentifier(name, fallbackIndex: i + 1)
                var suffix = 2
                while !reserved.insert("\(base)_\(suffix)".lowercased()).inserted { suffix += 1 }
                sheets[index].tables[i].name = "\(base)_\(suffix)"
            }
        }
    }

    /// The renames of a workbook, and those that only hold inside one sheet: what a sheet says about itself goes along with
    /// it, also when it is a copy and the original, or another sheet of that name, is there as well.
    static func take(from sheets: inout [Worksheet], epoch1904: Bool) -> (all: Self, own: [Int: Self]) {
        var result = Self()
        var own: [Int: Self] = [:]
        var retained = Set<String>()
        for index in sheets.indices {
            let name = sheets[index].name
            if let old = sheets[index].previousName, !old.isExactly(name) {
                result.names[old.lowercased()] = name
                own[index] = Self(names: [old.lowercased(): name])
            } else {
                retained.insert(name.lowercased())
            }
            sheets[index].previousName = nil
        }
        // A renamed copy can join the workbook while its original is still present.
        for key in retained { result.names.removeValue(forKey: key) }

        retained.removeAll()
        for index in sheets.indices {
            let edits = sheets[index].resolveTableEdits(epoch1904: epoch1904)
            let renamed = Set(edits.values.map { $0.name.lowercased() })
            retained.formUnion(sheets[index].tables.map { $0.name.lowercased() }.filter { !renamed.contains($0) })
            guard !edits.isEmpty else { continue }
            own[index, default: Self()].tables = edits
            // A column edit on the original outranks a local rename on a copy, in either tab order.
            result.tables.merge(edits) { first, next in
                next.name.caseInsensitiveCompare(next.oldName) == .orderedSame ? next : first
            }
        }
        for key in retained { result.tables.removeValue(forKey: key) }
        return (result, own)
    }

    func inside(_ own: Self?) -> Self {
        guard let own else { return self }
        return Self(names: names.merging(own.names) { $1 }, tables: tables.merging(own.tables) { $1 })
    }

    func name(_ old: String) -> String { names[old.lowercased()] ?? old }

    func formula(_ expression: String) -> String {
        formula(expression, in: nil)
    }

    func formula(_ expression: String, in scope: String?) -> String {
        FormulaLexer.mapReferences(in: expression, tables: !tables.isEmpty, table: { explicit, token in
            guard let key = explicit ?? scope, let edit = tables[key.lowercased()] else { return nil }
            return edit.rewrite(token, qualified: explicit != nil)
        }, sheet: { names[$0.lowercased()] })
    }

    func pivot(_ original: PivotTable) -> PivotTable {
        var result = original
        result.sourceSheetName = name(original.sourceSheetName)
        result.namedSource = original.namedSource.map { source in
            PivotTable.NamedSource(name: tables[source.name.lowercased()]?.name ?? source.name, sheet: source.sheet.map(name))
        }
        result.targetSheetName = name(original.targetSheetName)
        if let edit = table(on: result.sourceSheetName, range: original.sourceRange) {
            result.rowFields = result.rowFields.map(edit.column)
            result.columnFields = result.columnFields.map(edit.column)
            for i in result.valueFields.indices { result.valueFields[i].sourceColumn = edit.column(result.valueFields[i].sourceColumn) }
            for i in result.filterFields.indices { result.filterFields[i].sourceColumn = edit.column(result.filterFields[i].sourceColumn) }
        }
        return result
    }
}

extension Worksheet {
    mutating func updateSheetReferences(_ changes: SheetRenames, originalSheet: String? = nil) {
        let sheet = originalSheet ?? name
        defer { previousTables = nil; editedHeaders.removeAll() }
        for (address, var cell) in cells {
            var changed = false
            if let old = cell.formula, old.contains("!") || !changes.tables.isEmpty {
                let scope = changes.scope(on: sheet, at: address)
                let updated = changes.formula(old, in: scope)
                if !updated.isExactly(old) {
                    // Setting a formula normally promotes it to a dynamic array. A rename keeps the original kind.
                    let implicit = cell.usesImplicitIntersection, range = cell.legacyArrayRange
                    cell.formula = updated
                    cell.usesImplicitIntersection = implicit
                    cell.legacyArrayRange = range
                    changed = true
                }
            }
            if let link = cell.hyperlink, !Self.isExternalLink(link) {
                let updated = changes.formula(link)
                if !updated.isExactly(link) { cell.hyperlink = updated; changed = true }
            }
            if changed { self[address] = cell }
        }
        definedNames = definedNames.mapValues(changes.formula)
        for i in keptNames.indices { _ = changes.patch(&keptNames[i]) }
        for i in tables.indices {
            if originalSheet != nil, let edit = changes.tables[tables[i].name.lowercased()] {
                tables[i].name = edit.name
                tables[i].columnNames = tables[i].columnNames.map(edit.column)
            }
            tables[i].sheetName = changes.name(tables[i].sheetName)
            if var xml = tables[i].sourceTableElement, changes.patch(&xml) { tables[i].sourceTableElement = xml }
        }
        for i in drawings.indices {
            if var properties = drawings[i].nonVisualProperties {
                for j in properties.relationships.indices { properties.relationships[j].renameLink(changes) }
                drawings[i].nonVisualProperties = properties
            }
            if let name = drawings[i].chartSource?.sheet { drawings[i].chartSource?.sheet = changes.name(name) }
            if var xml = drawings[i].chartXML, changes.patch(&xml) { drawings[i].chartXML = xml }
        }
        for i in preservedDrawingAnchors.indices {
            _ = changes.patch(&preservedDrawingAnchors[i].element)
            for j in preservedDrawingAnchors[i].relationships.indices {
                preservedDrawingAnchors[i].relationships[j].renameLink(changes)
            }
        }
        for i in preservedVMLRelationships.indices { preservedVMLRelationships[i].renameLink(changes) }
        for i in dataValidations.indices {
            let scope = changes.scope(on: sheet, ranges: dataValidations[i].ranges)
            dataValidations[i].formula1 = dataValidations[i].formula1.map { changes.formula($0, in: scope) }
            dataValidations[i].formula2 = dataValidations[i].formula2.map { changes.formula($0, in: scope) }
        }
        for i in conditionalFormats.indices { conditionalFormats[i].rename(changes, sheet: sheet) }
        for i in sparklineGroups.indices {
            for j in sparklineGroups[i].items.indices {
                let old = sparklineGroups[i].items[j].formula
                sparklineGroups[i].items[j].formula = changes.formula(old)
            }
        }
    }
}

extension ConditionalFormatRule {
    fileprivate mutating func rename(_ changes: SheetRenames, sheet: String) {
        let scope = changes.scope(on: sheet, ranges: ranges)
        func patch(_ element: inout XMLElement) {
            _ = changes.mapReferences(&element, sheet: sheet, scope: scope, name: changes.name, formula: changes.formula)
        }
        formulas = formulas.map { changes.formula($0, in: scope) }
        colorScaleStops = colorScaleStops?.map { ColorScaleStop(kind: $0.kind, value: $0.value.map { changes.formula($0, in: scope) }) }
        if let formula = details?.activeFormula { details?.activeFormula = changes.formula(formula, in: scope) }
        if var graphic = details?.graphic { patch(&graphic); details?.graphic = graphic }
        if var graphic = details?.extendedGraphic { patch(&graphic); details?.extendedGraphic = graphic }

        guard let old = source.value else { return }
        func renamed(_ element: ConditionalFormatElement?) -> ConditionalFormatElement? {
            guard var element else { return nil }
            patch(&element.rule)
            return element
        }
        var read = old.read
        read.rename(changes, sheet: sheet)
        source.value = ConditionalFormatSource(
            home: old.home, id: old.id, main: renamed(old.main), extended: renamed(old.extended), read: read
        )
    }
}

extension SpreadsheetSource {
    // Keep the comparison model aligned with the XML that will be reused. This keeps shared formulas,
    // array ranges, pivot caches and unmodeled formatting intact even when there are other edits.
    mutating func renameReferences(_ changes: SheetRenames) {
        originalNames = originalNames.mapValues(changes.formula)
        for i in originalPivots.indices { originalPivots[i].model = changes.pivot(originalPivots[i].model) }
        for i in chartSheetNames.indices { _ = changes.patch(&chartSheetNames[i].element) }
        let prior = renames.tables
        for path in originals.keys {
            guard let old = originals[path]?.name else { continue }
            let now = changes.name(renames.name(old))
            renames.names[old.lowercased()] = old == now ? nil : now
            for table in originals[path]?.tables ?? [] {
                guard let edit = changes.tables[table.name.lowercased()] else { continue }
                var combined = prior.values.first { $0.name == table.name }
                    ?? TableRename(oldName: table.name, name: table.name, sheet: old, range: table.range, columns: [:])
                combined.append(edit)
                renames.tables[combined.oldName.lowercased()] = combined
            }
            originals[path]?.updateSheetReferences(changes, originalSheet: now)
        }
    }

    func packageWithRenamedSheets(limits: SecurityLimits) throws -> OPCPackage {
        guard !renames.isEmpty else { return package }
        var result = package
        for path in package.partPaths {
            if originals[path] != nil {
                try renames.patchSheet(path, sheetName: originals[path]?.name, in: &result, limits: limits)
            } else if path == workbookPath || Self.carriesReferences(path, in: package) {
                guard var doc = try package.xmlPart(path, limits: limits), renames.patch(&doc.root) else { continue }
                try result.setXMLPart(path, contentType: nil, document: doc)
            }
        }
        for (path, links) in package.relationshipsByPart {
            for (i, link) in links.enumerated() where !link.isExternal && link.type.hasSuffix("/hyperlink") && link.target.hasPrefix("#") {
                result.relationshipsByPart[path]?[i].target = renames.formula(link.target)
            }
        }
        return result
    }

    static func carriesReferences(_ path: String, in package: OPCPackage) -> Bool {
        let type = package.overrideContentTypes[path]?.lowercased() ?? ""
        if [".chart+xml", ".chartex+xml", ".drawing+xml", ".extended-properties+xml", ".pivotcachedefinition+xml",
            ".table+xml", ".querytable+xml", ".pivottable+xml", ".chartsheet+xml"].contains(where: type.hasSuffix) {
            return true
        }
        let lower = path.lowercased()
        guard lower.hasSuffix(".xml") else { return false }
        if lower == "/docprops/app.xml" || lower.hasPrefix("/xl/pivotcache/pivotcachedefinition") { return true }
        return ["/xl/charts/", "/xl/chartsheets/", "/xl/drawings/", "/xl/tables/", "/xl/querytables/",
                "/xl/pivottables/", "/xl/macrosheets/", "/xl/dialogsheets/"].contains { lower.hasPrefix($0) }
    }
}

extension SheetRenames {
    fileprivate func patchSheet(_ path: String, sheetName: String?, in package: inout OPCPackage, limits: SecurityLimits) throws {
        // Most worksheets have no qualified references. Numeric XML entities may encode the separator.
        if tables.isEmpty, let raw = try package.partData(path, limits: limits),
           !raw.contains(33), raw.range(of: Data("&#".utf8)) == nil {
            return
        }
        // Worksheets have a per-row XML node budget. Do not materialize a complete sheet to rename a tab.
        var rows = Data()
        var changed = false
        let root = try SpreadsheetXML.streamPart(package, path, limits, element: "row", in: ["worksheet", "sheetData"]) { row in
            var node = row
            if patch(&node, sheet: sheetName) { changed = true }
            rows.append(contentsOf: try XMLWriter.serializeElement(node).utf8)
        }
        guard var sheet = root else { return }
        if patch(&sheet, sheet: sheetName) { changed = true }
        guard changed else { return }
        let marker = UUID().uuidString
        if !rows.isEmpty, let pos = sheet.children.firstIndex(where: {
            if case .element(let el) = $0 { return el.localName == "sheetData" }
            return false
        }), case .element(var data) = sheet.children[pos] {
            data.children = [.text(marker)]
            sheet.children[pos] = .element(data)
        }
        var xml = try XMLWriter.serialize(SwiftOfficeCore.XMLDocument(root: sheet))
        if !rows.isEmpty {
            guard let slot = xml.range(of: Data(marker.utf8)) else { throw OfficeError.invalidWorkbook("Missing sheetData") }
            xml.replaceSubrange(slot, with: rows)
        }
        package.setBinaryPart(path, data: xml)
    }

    func patch(_ node: inout SwiftOfficeCore.XMLElement, sheet: String? = nil) -> Bool {
        mapReferences(&node, sheet: sheet, name: name, formula: formula)
    }

    fileprivate func mapReferences(
        _ node: inout XMLElement, parent: String = "", titles: Bool = false, sheet: String? = nil, scope: String? = nil,
        name: (String) -> String, formula: (String, String?) -> String
    ) -> Bool {
        let kind = node.localName
        let context = tableScope(node, sheet: sheet) ?? scope
        let edit = context.flatMap { tables[$0.lowercased()] }
        var changed = false
        for i in node.attributes.indices {
            let key = node.attributes[i].localName
            let value = node.attributes[i].value
            let updated: String
            switch (kind, key) {
            case ("table", "name"), ("table", "displayName"):
                guard let edit, !edit.oldName.isExactly(edit.name) else { continue }
                updated = edit.name
            case ("tableColumn", "name"), ("cacheField", "name"):
                guard let edit, let column = edit.columns[SpreadsheetXML.unescape(value).lowercased()] else { continue }
                updated = SpreadsheetXML.escapeAttribute(column)
            case ("worksheetSource", "name"), ("rangeSet", "name"):
                guard node.attribute(localName: "id") == nil else { continue }
                updated = formula(value, nil)
            case ("sheet", "name") where parent == "sheets":
                updated = name(value)
            case ("worksheetSource", "sheet"), ("rangeSet", "sheet"):
                guard node.attribute(localName: "id") == nil else { continue }
                updated = name(value)
            case ("hyperlink", "location") where node.attribute(localName: "id") == nil,
                 ("cfvo", "val") where node[attribute: "type"] == "formula",
                 (_, "textlink"), (_, "formula"), (_, "fmla"):
                updated = formula(value, context)
            default: continue
            }
            if !value.isExactly(updated) { node.attributes[i].value = updated; changed = true }
        }
        switch kind {
        case "f", "formula", "formula1", "formula2", "definedName", "calculatedColumnFormula", "totalsRowFormula",
             "FmlaLink", "FmlaRange":
            if !node.children.isEmpty, node.children.allSatisfy({ if case .text = $0 { true } else { false } }) {
                let text = node.textContent, updated = formula(text, context)
                if !updated.isExactly(text) { node.children = [.text(updated)]; changed = true }
            }
        case "lpstr" where titles:
            let text = node.textContent
            // The extended properties list also contains unquoted titles such as Data Set!Print_Area.
            let parts = text.split(separator: "!", omittingEmptySubsequences: false)
            let prefix = parts.dropLast().joined(separator: "!")
            var updated = name(text)
            if updated == text, !prefix.isEmpty, name(prefix) != prefix, let suffix = parts.last {
                updated = name(prefix) + "!" + suffix
            } else if updated == text, text.hasPrefix("'") {
                updated = formula(text, context)
            }
            if !updated.isExactly(text) { node.children = [.text(updated)]; changed = true }
        default: break
        }
        for i in node.children.indices {
            guard case .element(var child) = node.children[i] else { continue }
            if mapReferences(&child, parent: kind, titles: titles || kind == "TitlesOfParts", sheet: sheet,
                             scope: context, name: name, formula: formula) {
                node.children[i] = .element(child)
                changed = true
            }
        }
        return changed
    }
}

extension Workbook {
    static func checkReferences(
        _ expression: String, targets: ReferenceTargets, scope: String? = nil,
        at location: DocumentLocation?, object: String, into issues: inout [ValidationIssue]
    ) {
        let structured = expression.contains("[")
        guard structured || expression.contains("!") else { return }
        var missing = Set<String>(), reported = Set<String>()
        _ = FormulaLexer.mapReferences(in: expression, tables: structured, table: { explicit, token in
            guard let bracket = token.firstIndex(of: "[") else { return nil }
            let key = explicit ?? scope
            let columns = key.flatMap { targets.columns[$0.lowercased()] }
            func warn(_ code: String, _ text: String) {
                guard reported.insert(text).inserted else { return }
                issues.append(ValidationIssue(severity: .warning, code: code, location: location,
                                              elementName: object, message: "\(object) \(text)"))
            }
            if let key, let columns {
                _ = StructuredReference.mapColumns(in: token[bracket...]) { column in
                    if !columns.contains(column.lowercased()) {
                        warn("XLSX_MISSING_TABLE_COLUMN", "refers to the missing column '\(column)' in table '\(key)'.")
                    }
                    return nil
                }
            } else if let key {
                warn("XLSX_MISSING_TABLE_REFERENCE", "refers to the missing table '\(key)'.")
            } else {
                warn("XLSX_AMBIGUOUS_TABLE_REFERENCE", "has no unambiguous table for '\(token)'.")
            }
            return nil
        }, sheet: { name in
            if !targets.tabs.contains(name.lowercased()) { missing.insert(name) }
            return nil
        })
        for name in missing.sorted() { issues.append(missingReference(name, at: location, object: object)) }
    }

    fileprivate static func missingReference(_ name: String, at location: DocumentLocation?, object: String) -> ValidationIssue {
        ValidationIssue(
            severity: .warning, code: "XLSX_MISSING_SHEET_REFERENCE", location: location,
            elementName: object, message: "\(object) refers to the missing sheet '\(name)'."
        )
    }

    func checkObjectReferences(targets: ReferenceTargets, limits: SecurityLimits, into issues: inout [ValidationIssue]) {
        for (name, text) in definedNames {
            Self.checkReferences(text, targets: targets, at: nil, object: name, into: &issues)
        }
        if let source {
            for element in keptNames + sheets.flatMap(\.keptNames) + source.chartSheetNames.map(\.element) {
                let name = element[attribute: "name"] ?? "definedName"
                Self.checkReferences(element.textContent, targets: targets, at: .part(source.workbookPath), object: name, into: &issues)
            }
        }
        for (index, sheet) in sheets.enumerated() {
            let loc = DocumentLocation.sheet(index, name: sheet.name)
            for (name, text) in sheet.definedNames {
                Self.checkReferences(text, targets: targets, at: loc, object: name, into: &issues)
            }
            for drawing in sheet.drawings {
                if let name = drawing.chartSource?.sheet, !targets.tabs.contains(name.lowercased()) {
                    issues.append(Self.missingReference(name, at: loc, object: "chart"))
                }
            }
            for rule in sheet.dataValidations {
                for text in [rule.formula1, rule.formula2].compactMap({ $0 }) {
                    Self.checkReferences(text, targets: targets, scope: sheet.tableName(for: rule.ranges),
                                         at: loc, object: "dataValidation", into: &issues)
                }
            }
            for rule in sheet.conditionalFormats {
                for text in rule.allFormulas {
                    Self.checkReferences(text, targets: targets, scope: sheet.tableName(for: rule.ranges),
                                         at: loc, object: "conditionalFormatting", into: &issues)
                }
            }
            for group in sheet.sparklineGroups {
                for item in group.items {
                    let cell = DocumentLocation.sheet(index, name: sheet.name, cell: item.location.description)
                    Self.checkReferences(item.formula, targets: targets, at: cell, object: "sparkline", into: &issues)
                }
            }
        }
        for pivot in pivotTables {
            for name in Set([pivot.sourceSheetName, pivot.targetSheetName]) where !targets.tabs.contains(name.lowercased()) {
                issues.append(Self.missingReference(name, at: nil, object: pivot.name))
            }
        }
        guard let source else { return }
        source.checkPreservedReferences(on: sheets, targets: targets, limits: limits, into: &issues)
    }
}

extension SpreadsheetSource {
    fileprivate func checkPreservedReferences(
        on sheets: [Worksheet], targets: ReferenceTargets, limits: SecurityLimits, into issues: inout [ValidationIssue]
    ) {
        var charts = [String: XMLElement]()
        for sheet in sheets {
            for drawing in sheet.drawings {
                if let path = drawing.chartPath, let xml = drawing.chartXML { charts[path] = xml }
            }
            guard let path = path(of: sheet), let raw = package.partData(path),
                  raw.range(of: Data("extLst".utf8)) != nil else { continue }
            let root = try? SpreadsheetXML.streamPart(package, path, limits, element: "row", in: ["worksheet", "sheetData"]) { _ in }
            if var ext = root?.firstChild(localName: "extLst") {
                // These rules are in the model, where they can be gone by now.
                ext.children.removeAll { if case .element(let item) = $0 { ConditionalFormatExtension.isOwn(item) } else { false } }
                renames.check(&ext, path: path, targets: targets, into: &issues)
            }
        }
        for path in package.partPaths where Self.carriesReferences(path, in: package) {
            if var chart = charts[path] {
                SheetRenames().check(&chart, path: path, targets: targets, into: &issues)
            } else if var node = try? package.xmlPart(path, limits: limits)?.root, node.localName != "Properties" {
                renames.check(&node, path: path, targets: targets, into: &issues)
            }
        }
        for (path, links) in package.relationshipsByPart {
            for link in links where !link.isExternal && link.type.hasSuffix("/hyperlink") && link.target.hasPrefix("#") {
                Workbook.checkReferences(renames.formula(link.target), targets: targets, at: .part(path), object: link.id, into: &issues)
            }
        }
    }
}

extension SheetRenames {
    fileprivate func check(_ node: inout XMLElement, path: String, targets: ReferenceTargets, into issues: inout [ValidationIssue]) {
        let object = node.localName
        _ = mapReferences(&node, name: { name in
            let current = self.name(name)
            if !targets.tabs.contains(current.lowercased()) {
                issues.append(Workbook.missingReference(current, at: .part(path), object: object))
            }
            return name
        }, formula: { text, context in
            let current = context.map { tables[$0.lowercased()]?.name ?? $0 }
            Workbook.checkReferences(formula(text, in: context), targets: targets, scope: current,
                                     at: .part(path), object: object, into: &issues)
            return text
        })
    }
}
