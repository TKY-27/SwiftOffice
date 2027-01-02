import Foundation
import SwiftOfficeCore
import SwiftOfficeRender

struct SheetName {
    static let forbidden = CharacterSet(charactersIn: ":\\/?*[]\r\n")
    static let limit = 31
    let value: String
    let length: Int

    init(_ name: String, imported: Bool = false) {
        value = name
        // Imported names retain their ST_Xstring spelling in workbook.xml.
        length = (imported ? SpreadsheetXML.unescape(name) : name).utf16.count
    }

    var tooLong: Bool { length > Self.limit }
    var reserved: Bool { value.caseInsensitiveCompare("History") == .orderedSame }
    var disallowed: Bool {
        value.rangeOfCharacter(from: Self.forbidden) != nil || value.hasPrefix("'") || value.hasSuffix("'")
            || XMLWriter.containsInvalidXMLCharacters(value) != nil
    }
    var valid: Bool { !value.isEmpty && !tooLong && !reserved && !disallowed }

    func check() throws(OfficeError) {
        guard valid else { throw .invalidSheetName(value) }
    }
}

extension Workbook {
    /// Checks sheet names, merged cells, tables, formulas, colors, links and data validation rules.
    ///
    /// A missing sheet in a reference produces an `XLSX_MISSING_SHEET_REFERENCE` warning. The reference
    /// stays intact so adding the sheet back can restore it. Missing table columns and structured references
    /// without a clear table are also warnings.
    ///
    /// A report without errors does not guarantee that saving works; `data(password:)` lists what else is checked then.
    /// Some errors, such as merged cells that overlap, do not stop saving, but Excel can then repair or refuse the
    /// file.
    public func validate(limits: SecurityLimits = .standard) -> ValidationReport {
        var issues = importIssues
        issues += source?.package.missingRelationshipIssues(code: "XLSX_MISSING_RELATIONSHIP", limits: limits) ?? []

        let hasVisibleTab = source?.tabs.contains(where: \.isVisibleSheet) == true
        if sheets.isEmpty && !hasVisibleTab {
            issues.append(ValidationIssue(
                severity: .error,
                code: "XLSX_EMPTY_WORKBOOK",
                message: "Workbook must contain at least one worksheet."
            ))
            return ValidationReport(issues: issues)
        }

        if !hasVisibleTab && sheets.allSatisfy(\.isHidden) {
            issues.append(ValidationIssue(
                severity: .error,
                code: "XLSX_ALL_SHEETS_HIDDEN",
                message: "Excel requires at least one visible worksheet in a workbook."
            ))
        }

        issues += invalidLengths()
        issues += invalidNames().map { sheet, name in
            ValidationIssue(
                severity: .error, code: "XLSX_INVALID_NAME", location: sheet.map { .sheet($0, name: sheets[$0].name) }, elementName: name,
                message: "The defined name '\(name)' is used twice, looks like a cell, or has characters that Excel does not allow."
            )
        }

        var seenSheetNames = Set<String>()
        var seenTableNames = Set<String>()
        let targets = ReferenceTargets(self), externalLinks = externalLinkCount
        var formulaParseErrors: [String: String?] = [:]

        issues += nonCellFormulaIssues()
        issues += incompleteFormatIssues()
        for (sheetIdx, sheet) in sheets.enumerated() {
            let sheetLoc = DocumentLocation.sheet(sheetIdx, name: sheet.name)
            if let issue = sheet.invalidColor(sheetIndex: sheetIdx) { issues.append(issue) }
            if let source, !sheet.hasSameConditionalFormats(as: source.original(of: sheet)),
               sheet.losesConditionalFormatExtensions(in: source.home) {
                issues.append(ValidationIssue(
                    severity: .warning, code: "XLSX_CONDITIONAL_FORMAT_EXTENSION_LOST", location: sheetLoc,
                    message: "Saving drops an extension or an alternative version of conditional formats, because it belonged to rules "
                        + "that stood together and were changed, moved or removed."
                ))
            }
            Self.validateSheetName(
                SheetName(sheet.name, imported: source?.original(of: sheet)?.name == sheet.name),
                sheetIndex: sheetIdx,
                seenSheetNames: &seenSheetNames,
                into: &issues
            )
            Self.validateMergedRangesAndTables(
                on: sheet,
                sheetLoc: sheetLoc,
                seenTableNames: &seenTableNames,
                into: &issues
            )
            Self.validateSheetCells(
                on: sheet,
                sheetIndex: sheetIdx,
                targets: targets,
                formulaParseErrors: &formulaParseErrors,
                externalLinks: externalLinks,
                into: &issues
            )
            Self.validateSheetSizes(
                on: sheet, original: source?.original(of: sheet), sheetLoc: sheetLoc, into: &issues
            )
            Self.validateSheetDrawings(
                on: sheet,
                sheetLoc: sheetLoc,
                limits: limits,
                into: &issues
            )
        }

        let sheetNames = Set(sheets.map(\.name))
        // An imported pivot table keeps its parts, even when its source is another workbook.
        let imported = source?.originalPivots.map(\.model) ?? []
        for pivot in pivotTables where !imported.contains(pivot) {
            for name in Set([pivot.sourceSheetName, pivot.targetSheetName]).subtracting(sheetNames).sorted() {
                issues.append(ValidationIssue(
                    severity: .error, code: "XLSX_PIVOT_SHEET_MISSING", elementName: pivot.name,
                    message: "Pivot table '\(pivot.name)' refers to the missing worksheet '\(name)'."
                ))
            }
        }
        for pivot in pivotTables where pivot.followingSource(in: self) == nil {
            issues.append(ValidationIssue(
                severity: .warning, code: "XLSX_PIVOT_SOURCE_UNKNOWN",
                location: sheets.firstIndex { $0.name == pivot.targetSheetName }.map { .sheet($0, name: pivot.targetSheetName) },
                message: "The source '\(pivot.namedSource?.name ?? "")' of the pivot table '\(pivot.name)' is not a table or a plain range."
            ))
        }
        checkObjectReferences(targets: targets, limits: limits, into: &issues)
        issues.append(contentsOf: validateDataValidations())
        return ValidationReport(issues: issues)
    }

    private static func validateSheetName(
        _ name: SheetName,
        sheetIndex: Int,
        seenSheetNames: inout Set<String>,
        into issues: inout [ValidationIssue]
    ) {
        let trimmed = name.value
        if trimmed.isEmpty {
            issues.append(ValidationIssue(
                severity: .error,
                code: "XLSX_EMPTY_SHEET_NAME",
                location: .sheet(sheetIndex),
                message: "Worksheet at index \(sheetIndex) has an empty name."
            ))
            return
        }
        let sheetLoc = DocumentLocation.sheet(sheetIndex, name: trimmed)
        if name.tooLong {
            issues.append(ValidationIssue(
                severity: .error,
                code: "XLSX_SHEET_NAME_TOO_LONG",
                location: sheetLoc,
                elementName: trimmed,
                message: "Worksheet name '\(trimmed)' exceeds Excel's 31-character limit."
            ))
        }
        if name.disallowed {
            issues.append(ValidationIssue(
                severity: .error,
                code: "XLSX_INVALID_SHEET_NAME",
                location: sheetLoc,
                elementName: trimmed,
                message: "Worksheet name '\(trimmed)' contains characters disallowed by Excel."
            ))
        }
        let lowerName = trimmed.lowercased()
        if name.reserved {
            issues.append(ValidationIssue(
                severity: .error,
                code: "XLSX_INVALID_SHEET_NAME",
                location: sheetLoc,
                elementName: trimmed,
                message: "Worksheet name '\(trimmed)' is reserved by Excel."
            ))
        }
        if !seenSheetNames.insert(lowerName).inserted {
            issues.append(ValidationIssue(
                severity: .error,
                code: "XLSX_DUPLICATE_SHEET_NAME",
                location: sheetLoc,
                elementName: trimmed,
                message: "Duplicate worksheet name '\(trimmed)' (case-insensitive)."
            ))
        }
    }

    /// Excel repairs a file in which merged cells overlap.
    static func validateMerges(on sheet: Worksheet, sheetLoc: DocumentLocation, into issues: inout [ValidationIssue]) {
        for (earlier, later) in overlaps(among: sheet.mergedRanges) {
            issues.append(ValidationIssue(
                severity: .error,
                code: "XLSX_OVERLAPPING_MERGES",
                location: sheetLoc,
                elementName: sheet.name,
                message: "Merged ranges \(sheet.mergedRanges[earlier]) and \(sheet.mergedRanges[later]) "
                    + "overlap on worksheet '\(sheet.name)'."
            ))
        }
    }

    private static func validateMergedRangesAndTables(
        on sheet: Worksheet,
        sheetLoc: DocumentLocation,
        seenTableNames: inout Set<String>,
        into issues: inout [ValidationIssue]
    ) {
        validateMerges(on: sheet, sheetLoc: sheetLoc, into: &issues)
        for (earlier, later) in overlaps(among: sheet.tables.map(\.range)) {
            let (a, b) = (sheet.tables[earlier], sheet.tables[later])
            issues.append(ValidationIssue(
                severity: .error,
                code: "XLSX_OVERLAPPING_TABLES",
                location: sheetLoc,
                elementName: b.name,
                message: "Tables '\(a.name)' (\(a.range.normalized)) and '\(b.name)' (\(b.range.normalized)) "
                    + "overlap on worksheet '\(sheet.name)'."
            ))
        }
        for tbl in sheet.tables {
            let lowerTbl = tbl.name.lowercased()
            if tbl.name.isEmpty || !seenTableNames.insert(lowerTbl).inserted {
                issues.append(ValidationIssue(
                    severity: .error,
                    code: "XLSX_INVALID_OR_DUPLICATE_TABLE",
                    location: sheetLoc,
                    elementName: tbl.name,
                    message: "Table '\(tbl.name)' is empty or duplicates another table name in the workbook."
                ))
            } else if tbl.sanitizedFrom != nil || Workbook.sanitizeTableIdentifier(tbl.name, fallbackIndex: 1) != tbl.name {
                issues.append(ValidationIssue(
                    severity: .warning,
                    code: "XLSX_TABLE_NAME_SANITIZED",
                    location: sheetLoc,
                    elementName: tbl.name,
                    message: "Table name '\(tbl.sanitizedFrom ?? tbl.name)' is saved as a valid Excel identifier."
                ))
            }
        }
    }

    /// Indices of ranges that share cells. Names each range at most once as the second of a pair: a small file can hold
    /// thousands of equal ranges, and all their pairs would fill the memory.
    private static func overlaps(among ranges: [CellRange]) -> [(Int, Int)] {
        let ranges = ranges.map(\.normalized)
        var found: [(Int, Int)] = []
        // Goes down the sheet. `open` holds ranges without a column in common, from left to right.
        var open: [Int] = []
        for index in ranges.indices.sorted(by: { (ranges[$0].start.row, $0) < (ranges[$1].start.row, $1) }) {
            let range = ranges[index]
            var low = 0, high = open.count
            while low < high {
                let middle = (low + high) / 2
                if ranges[open[middle]].end.column < range.start.column { low = middle + 1 } else { high = middle }
            }
            var isFree = true
            while low < open.count, ranges[open[low]].start.column <= range.end.column {
                if ranges[open[low]].end.row >= range.start.row {
                    found.append((min(open[low], index), max(open[low], index)))
                    isFree = false
                    break
                }
                open.remove(at: low)
            }
            if isFree { open.insert(index, at: low) }
        }
        return found.sorted { ($0.0, $0.1) < ($1.0, $1.1) }
    }

    /// Sizes that are still as in the source file are kept when saving.
    static func validateSheetSizes(
        on sheet: Worksheet,
        original: Worksheet?,
        sheetLoc: DocumentLocation,
        into issues: inout [ValidationIssue]
    ) {
        for (column, width) in sheet.columnWidths.sorted(by: { $0.key < $1.key })
        where original?.columnWidths[column] != width
            && !((1...CellAddress.maxColumn).contains(column) && (0...255).contains(width)) {
            issues.append(ValidationIssue(
                severity: .error, code: "XLSX_INVALID_COLUMN_WIDTH", location: sheetLoc, elementName: sheet.name,
                message: "Column \(column) has the width \(width). Excel allows 0 to 255."
            ))
        }
        for (row, height) in sheet.rowHeights.sorted(by: { $0.key < $1.key })
        where original?.rowHeights[row] != height
            && !((1...CellAddress.maxRow).contains(row) && (0...409.5).contains(height)) {
            issues.append(ValidationIssue(
                severity: .error, code: "XLSX_INVALID_ROW_HEIGHT", location: sheetLoc, elementName: sheet.name,
                message: "Row \(row) has the height \(height). Excel allows 0 to 409.5 points."
            ))
        }
    }

    /// What saving refuses in a single cell.
    private static func unsavableContent(of cell: Cell) -> (code: String, message: String)? {
        switch cell.value {
        case .text(let text) where text.utf16.count > 32_767:
            return ("XLSX_TEXT_TOO_LONG", "The text has more than 32,767 UTF-16 units.")
        case .number(let number) where !number.isFinite:
            return ("XLSX_INVALID_NUMBER", "The number is infinite or not a number.")
        default: break
        }
        if let formula = cell.formula {
            let expression = formula.hasPrefix("=") ? formula.dropFirst() : formula[...]
            if expression.isEmpty { return ("XLSX_INVALID_FORMULA", "The formula is empty.") }
            if expression.utf16.count > 8192 {
                return ("XLSX_INVALID_FORMULA", "The formula has more than 8,192 UTF-16 units.")
            }
        }
        if let angle = cell.style.textRotation, angle != 0, (try? SpreadsheetStyles.encodeTextRotation(angle)) == nil {
            return ("XLSX_INVALID_STYLE", "The text rotation \(angle) is not between -90 and 90, or 255.")
        }
        if let size = cell.style.fontSize, !(1...409).contains(size) {
            return ("XLSX_INVALID_STYLE", "The font size \(size) is not between 1 and 409 points.")
        }
        return nil
    }

    private static func validateSheetCells(
        on sheet: Worksheet,
        sheetIndex: Int,
        targets: ReferenceTargets,
        formulaParseErrors: inout [String: String?],
        externalLinks: Int,
        into issues: inout [ValidationIssue]
    ) {
        if let part = sheet.changedArrayPart() {
            issues.append(ValidationIssue(
                severity: .error,
                code: "XLSX_ARRAY_PART_CHANGED",
                location: .sheet(sheetIndex, name: sheet.name, cell: part.cell.description),
                elementName: "\(sheet.name)!\(part.cell)",
                message: Worksheet.arrayPartMessage(cell: part.cell, anchor: part.anchor, sheet: sheet.name) + "."
            ))
        }
        for (addr, cell) in sheet.cells {
            let cellLoc = DocumentLocation.sheet(sheetIndex, name: sheet.name, cell: addr.description)
            if let problem = unsavableContent(of: cell) {
                issues.append(ValidationIssue(
                    severity: .error,
                    code: problem.code,
                    location: cellLoc,
                    elementName: "\(sheet.name)!\(addr)",
                    message: problem.message
                ))
            }
            if cell.lostLegacyFormula, cell.formula == nil {
                issues.append(ValidationIssue(
                    severity: .warning,
                    code: "XLSX_LEGACY_FORMULA_LOST",
                    location: cellLoc,
                    elementName: "\(sheet.name)!\(addr)",
                    message: "Could not translate the source formula. Only its cached result was imported."
                ))
            }
            if let target = cell.hyperlink, !Worksheet.isExternalLink(target) {
                Self.checkReferences(target, targets: targets, at: cellLoc, object: "hyperlink", into: &issues)
            }
            if let formula = cell.formula, !formula.isEmpty {
                let scope = formula.contains("[") ? sheet.tables.first { $0.range.contains(addr) }?.name : nil
                Self.checkReferences(formula, targets: targets, scope: scope, at: cellLoc, object: "formula", into: &issues)
                let errMessage: String?
                if let cached = formulaParseErrors[formula] {
                    errMessage = cached
                } else {
                    errMessage = Cell.formulaProblem(formula, externalLinks: externalLinks)
                    formulaParseErrors[formula] = errMessage
                }
                if let errMessage {
                    issues.append(ValidationIssue(
                        severity: .error,
                        code: "XLSX_INVALID_FORMULA",
                        location: cellLoc,
                        elementName: "\(sheet.name)!\(addr)",
                        message: "The formula '=\(formula)' is not valid: \(errMessage)"
                    ))
                }
            }
            if case .error(let errCode) = cell.value {
                issues.append(ValidationIssue(
                    severity: .warning,
                    code: "XLSX_FORMULA_ERROR_VALUE",
                    location: cellLoc,
                    elementName: "\(sheet.name)!\(addr)",
                    message: "Cell evaluates to error value \(errCode.rawValue)."
                ))
            }
            if let link = cell.hyperlink, LinkSafety.isUnsafe(link) {
                issues.append(ValidationIssue(
                    severity: .warning,
                    code: "XLSX_UNSAFE_HYPERLINK",
                    location: cellLoc,
                    elementName: "\(sheet.name)!\(addr)",
                    message: "The link '\(link)' can run a program or open a file."
                ))
            }
        }
    }

    private static func validateSheetDrawings(
        on sheet: Worksheet,
        sheetLoc: DocumentLocation,
        limits: SecurityLimits,
        into issues: inout [ValidationIssue]
    ) {
        for drawing in sheet.drawings {
            switch drawing.content {
            case .picture(let asset):
                let isReadable = drawing.isAuthored
                    ? (try? asset.normalizedForEmbedding(limits: limits)) != nil
                    : asset.data.isEmpty || (try? asset.metadata(limits: limits)) != nil
                if !isReadable {
                    issues.append(ValidationIssue(
                        severity: .error,
                        code: "XLSX_INVALID_IMAGE",
                        location: sheetLoc,
                        elementName: sheet.name,
                        message: "Embedded worksheet picture is malformed or exceeds security limits."
                    ))
                }
            case .chart(let chart):
                if chart.series.isEmpty && drawing.chartSource == nil {
                    issues.append(ValidationIssue(
                        severity: .warning,
                        code: "XLSX_EMPTY_CHART",
                        location: sheetLoc,
                        elementName: chart.title ?? sheet.name,
                        message: "Embedded worksheet chart contains no series."
                    ))
                }
            }
        }
    }

    /// The cells of a sheet from top to bottom. A file can have a rule for each cell.
    private struct SortedCells {
        private let all: [(address: CellAddress, cell: Cell)]

        init(_ sheet: Worksheet) {
            all = sheet.cells.map { ($0, $1) }.sorted { $0.0 < $1.0 }
        }

        private func firstIndex(inRow row: Int) -> Int {
            var low = 0, high = all.count
            while low < high {
                let middle = (low + high) / 2
                if all[middle].address.row < row { low = middle + 1 } else { high = middle }
            }
            return low
        }

        func inside(_ ranges: [CellRange]) -> [(address: CellAddress, cell: Cell)] {
            var found: Set<Int> = []
            for range in ranges.map(\.normalized) {
                let rows = firstIndex(inRow: range.start.row)..<firstIndex(inRow: range.end.row + 1)
                found.formUnion(rows.filter { range.contains(all[$0].address) })
            }
            return found.sorted().map { all[$0] }
        }
    }

    /// Evaluates populated worksheet cells against configured `<dataValidation>` rules.
    package func validateDataValidations() -> [ValidationIssue] {
        var issues: [ValidationIssue] = []
        for (sheetIdx, sheet) in sheets.enumerated() where !sheet.dataValidations.isEmpty {
            let cells = SortedCells(sheet)
            for dv in sheet.dataValidations where dv.type != .none && dv.type != .custom {
                let severity: ValidationIssue.Severity = switch dv.errorStyle {
                case .stop, .warning: .warning
                case .information: .info
                }
                let allowedListItems = resolveValidationList(dv.formula1, on: sheet)
                for (addr, cell) in cells.inside(dv.ranges) {
                    let cellLoc = DocumentLocation.sheet(sheetIdx, name: sheet.name, cell: addr.description)
                    if cell.value == .blank {
                        if !dv.allowsBlank {
                            issues.append(ValidationIssue(
                                severity: severity,
                                code: "XLSX_DATA_VALIDATION_VIOLATION",
                                location: cellLoc,
                                elementName: "\(sheet.name)!\(addr)",
                                message: dv.error ?? "Blank cell violates data validation rule (allowBlank=false)."
                            ))
                        }
                        continue
                    }
                    if !cellSatisfiesValidation(
                        cell: cell,
                        rule: dv,
                        on: sheet,
                        allowedListItems: allowedListItems
                    ) {
                        let valText = sheet.displayText(at: addr, uses1904DateSystem: uses1904DateSystem)
                        issues.append(ValidationIssue(
                            severity: severity,
                            code: "XLSX_DATA_VALIDATION_VIOLATION",
                            location: cellLoc,
                            elementName: "\(sheet.name)!\(addr)",
                            message: dv.error ?? "Cell value '\(valText)' violates \(dv.type.rawValue) data validation."
                        ))
                    }
                }
            }
        }
        return issues
    }

    private func expandDefinedNameIfPresent(_ expr: String, on sheet: Worksheet) -> String {
        var current = expr
        for _ in 0..<4 {
            if let localVal = sheet.definedNames.first(where: {
                $0.key.caseInsensitiveCompare(current) == .orderedSame
            })?.value {
                current = localVal.trimmingCharacters(in: .whitespacesAndNewlines)
                if current.hasPrefix("=") { current.removeFirst() }
                continue
            }
            if let globalVal = definedNames.first(where: {
                $0.key.caseInsensitiveCompare(current) == .orderedSame
            })?.value {
                current = globalVal.trimmingCharacters(in: .whitespacesAndNewlines)
                if current.hasPrefix("=") { current.removeFirst() }
                continue
            }
            break
        }
        return current
    }

    private func resolveTargetSheetAndRef(_ raw: String, defaultSheet: Worksheet) -> (Worksheet, String)? {
        if let bang = raw.lastIndex(of: "!") {
            var sName = String(raw[..<bang])
            if sName.hasPrefix("'") && sName.hasSuffix("'") && sName.count >= 2 {
                sName = String(sName.dropFirst().dropLast()).replacingOccurrences(of: "''", with: "'")
            }
            guard let found = self[sheet: sName] else { return nil }
            return (found, String(raw[raw.index(after: bang)...]))
        }
        return (defaultSheet, raw)
    }

    private func resolveValidationList(_ formula1: String?, on sheet: Worksheet) -> [String]? {
        guard var raw = formula1?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        if raw.hasPrefix("=") { raw.removeFirst() }
        if raw.hasPrefix("\"") && raw.hasSuffix("\"") && raw.count >= 2 {
            let inner = String(raw.dropFirst().dropLast()).replacingOccurrences(of: "\"\"", with: "\"")
            return inner.split(separator: ",", omittingEmptySubsequences: false).map {
                $0.trimmingCharacters(in: .whitespaces)
            }
        }
        raw = expandDefinedNameIfPresent(raw, on: sheet)
        if raw.hasPrefix("\"") && raw.hasSuffix("\"") && raw.count >= 2 {
            let inner = String(raw.dropFirst().dropLast()).replacingOccurrences(of: "\"\"", with: "\"")
            return inner.split(separator: ",", omittingEmptySubsequences: false).map {
                $0.trimmingCharacters(in: .whitespaces)
            }
        }
        guard let (targetSheet, refPart) = resolveTargetSheetAndRef(raw, defaultSheet: sheet) else {
            return nil
        }
        let cleanRef = refPart.replacingOccurrences(of: "$", with: "")
        if let range = try? CellRange(cleanRef), range.cellCount <= 4_096 {
            var items: [String] = []
            for r in range.normalized.start.row...range.normalized.end.row {
                for c in range.normalized.start.column...range.normalized.end.column {
                    let addr = CellAddress(uncheckedRow: r, column: c)
                    items.append(targetSheet.displayText(at: addr, uses1904DateSystem: uses1904DateSystem))
                }
            }
            return items
        }
        return nil
    }

    private func resolveValidationBound(_ expr: String?, on sheet: Worksheet) -> Double? {
        guard var raw = expr?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        if raw.hasPrefix("=") { raw.removeFirst() }
        raw = expandDefinedNameIfPresent(raw, on: sheet)
        if let d = Double(raw), d.isFinite { return d }
        guard let (targetSheet, refPart) = resolveTargetSheetAndRef(raw, defaultSheet: sheet) else {
            return nil
        }
        let clean = refPart.replacingOccurrences(of: "$", with: "")
        let addr: CellAddress?
        if let single = try? CellAddress(clean) {
            addr = single
        } else if let rng = try? CellRange(clean), rng.start == rng.end {
            addr = rng.start
        } else {
            addr = nil
        }
        if let addr, let cell = targetSheet.cells[addr] {
            switch cell.value {
            case .number(let n): return n
            case .date(let d): return SpreadsheetFormat.serial(d, epoch1904: uses1904DateSystem)
            default: return nil
            }
        }
        return nil
    }

    private func cellSatisfiesValidation(
        cell: Cell,
        rule: DataValidation,
        on sheet: Worksheet,
        allowedListItems: [String]?
    ) -> Bool {
        let op = rule.operator ?? .between
        switch rule.type {
        case .none, .custom:
            return true
        case .list:
            guard let allowedListItems else { return true }
            let rendered = SpreadsheetFormat.display(cell, epoch1904: uses1904DateSystem)
            return allowedListItems.contains { $0.caseInsensitiveCompare(rendered) == .orderedSame }
        case .textLength:
            let rendered = SpreadsheetFormat.display(cell, epoch1904: uses1904DateSystem)
            guard let b1 = resolveValidationBound(rule.formula1, on: sheet) else { return true }
            let b2 = resolveValidationBound(rule.formula2, on: sheet)
            return Self.matchesOperator(Double(rendered.count), op: op, b1: b1, b2: b2)
        case .whole:
            guard case .number(let n) = cell.value, n.isFinite, floor(n) == n else { return false }
            guard let b1 = resolveValidationBound(rule.formula1, on: sheet) else { return true }
            let b2 = resolveValidationBound(rule.formula2, on: sheet)
            return Self.matchesOperator(n, op: op, b1: b1, b2: b2)
        case .decimal:
            guard case .number(let n) = cell.value, n.isFinite else { return false }
            guard let b1 = resolveValidationBound(rule.formula1, on: sheet) else { return true }
            let b2 = resolveValidationBound(rule.formula2, on: sheet)
            return Self.matchesOperator(n, op: op, b1: b1, b2: b2)
        case .date, .time:
            let serial: Double
            switch cell.value {
            case .number(let n) where n.isFinite: serial = n
            case .date(let d): serial = SpreadsheetFormat.serial(d, epoch1904: uses1904DateSystem)
            default: return false
            }
            guard let b1 = resolveValidationBound(rule.formula1, on: sheet) else { return true }
            let b2 = resolveValidationBound(rule.formula2, on: sheet)
            return Self.matchesOperator(serial, op: op, b1: b1, b2: b2)
        }
    }

    private static func matchesOperator(_ val: Double, op: DataValidation.Operator, b1: Double, b2: Double?) -> Bool {
        switch op {
        case .between:
            guard let b2 else { return true }
            return val >= min(b1, b2) - 1e-12 && val <= max(b1, b2) + 1e-12
        case .notBetween:
            guard let b2 else { return true }
            return val < min(b1, b2) - 1e-12 || val > max(b1, b2) + 1e-12
        case .equal: return abs(val - b1) <= 1e-12
        case .notEqual: return abs(val - b1) > 1e-12
        case .greaterThan: return val > b1
        case .greaterThanOrEqual: return val >= b1 - 1e-12
        case .lessThan: return val < b1
        case .lessThanOrEqual: return val <= b1 + 1e-12
        }
    }
}

extension Workbook {
    /// One warning for each sheet whose conditional formats need too much calculation to appear on pages and in HTML.
    package func incompleteFormatIssues() -> [ValidationIssue] {
        guard sheets.contains(where: { !$0.conditionalFormats.isEmpty }) else { return [] }
        let book = withMissingResults()
        let evaluator = ConditionalFormatEvaluator(book, palette: appearance.palette)
        for index in sheets.indices {
            guard let areas = printAreas(of: book.sheets[index]) else { continue }
            _ = evaluator.looks(ofSheetAt: index, printed: areas)
        }
        return evaluator.incompleteSheets.sorted().map { index in
            ValidationIssue(
                severity: .warning, code: "XLSX_CONDITIONAL_FORMATS_NOT_SHOWN", location: .sheet(index, name: sheets[index].name),
                message: "Pages and HTML do not show all conditional formats, because they need too much calculation. The file keeps them."
            )
        }
    }
}

extension Worksheet {
    /// The first color that saving refuses, with the cell if it belongs to one.
    func invalidColor(sheetIndex: Int) -> ValidationIssue? {
        var value = tabColor?.invalidValue
        if value == nil {
            for rule in conditionalFormats {
                if let bad = rule.style?.firstInvalidColorValue
                    ?? rule.colorScaleColors.lazy.compactMap(\.invalidValue).first {
                    value = bad
                    break
                }
            }
        }
        if value == nil {
            for group in sparklineGroups {
                if let bad = SparklineGroup.colors.lazy.compactMap({ group[keyPath: $0].invalidValue }).first {
                    value = bad
                    break
                }
            }
        }
        if value == nil {
            for drawing in drawings {
                if case .chart(let chart) = drawing.content,
                   let bad = chart.series.lazy.compactMap({ $0.color?.invalidValue }).first {
                    value = bad
                    break
                }
            }
        }
        var address: CellAddress?
        if value == nil {
            var validStyles: Set<ObjectIdentifier> = []
            for (addr, cell) in cells {
                let style = cell.style
                if style.isDefaultStorage { continue }
                let id = style.storageIdentity
                if validStyles.contains(id) { continue }
                if style.firstInvalidColorValue != nil {
                    if let current = address {
                        if addr < current { address = addr }
                    } else {
                        address = addr
                    }
                } else {
                    validStyles.insert(id)
                }
            }
            value = address.flatMap { cells[$0]?.style.firstInvalidColorValue }
        }
        return value.map {
            ValidationIssue(
                severity: .error, code: "XLSX_INVALID_COLOR",
                location: .sheet(sheetIndex, name: name, cell: address?.description), message: OfficeColor.message(forInvalid: $0)
            )
        }
    }
}

extension Workbook {
    /// Source formats without an XLSX package cannot preserve a formula that Excel cannot read.
    package mutating func dropUnsupportedRuleFormulas() -> Int {
        let links = externalLinkCount
        func invalid(_ formula: String) -> Bool {
            !formula.isEmpty && (formula.utf16.count > 8192 || Cell.formulaProblem(formula, externalLinks: links) != nil)
        }
        let before = definedNames.count
        definedNames = definedNames.filter { !invalid($0.value) }
        var removed = before - definedNames.count
        for index in sheets.indices {
            let count = sheets[index].definedNames.count
            sheets[index].definedNames = sheets[index].definedNames.filter { !invalid($0.value) }
            removed += count - sheets[index].definedNames.count
            removed += sheets[index].dropRules(where: invalid)
        }
        return removed
    }

    /// Match by scope, target and formula slot so inserting or reordering rules leaves imported formulas alone.
    func nonCellFormulaIssues() -> [ValidationIssue] {
        var issues: [ValidationIssue] = []
        let links = externalLinkCount
        func check(_ formula: String, at target: String, location: DocumentLocation? = nil) {
            let clean = formula.hasPrefix("=") ? String(formula.dropFirst()) : formula
            do {
                try Cell.checkFormula(clean, at: target, externalLinks: links)
            } catch {
                issues.append(ValidationIssue(
                    severity: .error, code: "XLSX_INVALID_FORMULA", location: location, elementName: target,
                    message: error.localizedDescription
                ))
            }
        }
        for (name, formula) in definedNames where !formula.isEmpty && !formula.isExactly(source?.originalNames[name] ?? "") {
            check(formula, at: "defined name \(name)")
        }
        for (index, sheet) in sheets.enumerated() {
            let original = sheet.sourcePath.flatMap { source?.originals[$0] }
            let location = DocumentLocation.sheet(index, name: sheet.name)
            for (name, formula) in sheet.definedNames where !formula.isEmpty && !formula.isExactly(original?.definedNames[name] ?? "") {
                check(formula, at: "defined name \(sheet.name)!\(name)", location: location)
            }
            var remaining: [String: [ExactText: Int]] = [:]
            original?.forEachRuleFormula { target, formula in
                remaining[target, default: [:]][ExactText(formula), default: 0] += 1
            }
            sheet.forEachRuleFormula { target, formula in
                if let count = remaining[target]?[ExactText(formula)], count > 0 {
                    remaining[target]?[ExactText(formula)] = count - 1
                } else {
                    check(formula, at: "\(sheet.name) \(target)", location: location)
                }
            }
        }
        return issues
    }
}

extension Worksheet {
    package mutating func dropRules(where reject: (String) -> Bool) -> Int {
        let count = dataValidations.count + conditionalFormats.count
        dataValidations.removeAll { rule in
            rule.formula1.map(reject) == true || rule.formula2.map(reject) == true
        }
        conditionalFormats.removeAll { $0.allFormulas.contains(where: reject) }
        var removed = count - dataValidations.count - conditionalFormats.count
        for index in sparklineGroups.indices {
            let before = sparklineGroups[index].items.count
            sparklineGroups[index].items.removeAll { reject($0.formula) }
            removed += before - sparklineGroups[index].items.count
        }
        sparklineGroups.removeAll { $0.items.isEmpty }
        return removed
    }

    fileprivate func forEachRuleFormula(_ visit: (String, String) -> Void) {
        for rule in dataValidations {
            let ranges = rule.ranges.map(\.description).joined(separator: " ")
            for (index, formula) in [rule.formula1, rule.formula2].enumerated() {
                if let formula, !formula.isEmpty { visit("validation \(ranges) formula\(index + 1)", formula) }
            }
        }
        for rule in conditionalFormats {
            let ranges = rule.ranges.map(\.description).joined(separator: " ")
            for (index, formula) in rule.allFormulas.enumerated() where !formula.isEmpty {
                visit("conditional format \(ranges) formula\(index + 1)", formula)
            }
        }
        for group in sparklineGroups {
            for item in group.items { visit("sparkline \(item.location)", item.formula) }
        }
    }
}
