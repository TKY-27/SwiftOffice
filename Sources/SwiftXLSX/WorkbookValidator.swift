import Foundation
import SwiftOfficeCore
import SwiftOfficeRender

extension Workbook {
    /// Validates ECMA-376 SpreadsheetML structure, worksheet names, merged ranges, formulas, tables, and links.
    public func validate(limits: SecurityLimits = .standard) -> ValidationReport {
        var issues: [ValidationIssue] = []

        if sheets.isEmpty {
            issues.append(ValidationIssue(
                severity: .error,
                code: "XLSX_EMPTY_WORKBOOK",
                message: "Workbook must contain at least one worksheet."
            ))
            return ValidationReport(issues: issues)
        }

        if sheets.allSatisfy(\.isHidden) {
            issues.append(ValidationIssue(
                severity: .error,
                code: "XLSX_ALL_SHEETS_HIDDEN",
                message: "Excel requires at least one visible worksheet in a workbook."
            ))
        }

        var seenSheetNames = Set<String>()
        var seenTableNames = Set<String>()
        let forbiddenChars = CharacterSet(charactersIn: ":\\/?*[]\r\n")
        let parser = FormulaParser()
        var formulaParseErrors: [String: String?] = [:]

        for (sheetIdx, sheet) in sheets.enumerated() {
            let sheetLoc = ValidationLocation.sheet(sheetIdx, name: sheet.name)
            Self.validateSheetName(
                sheet.name,
                sheetIndex: sheetIdx,
                forbiddenChars: forbiddenChars,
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
                parser: parser,
                formulaParseErrors: &formulaParseErrors,
                into: &issues
            )
            Self.validateSheetDrawings(
                on: sheet,
                sheetLoc: sheetLoc,
                limits: limits,
                into: &issues
            )
        }

        issues.append(contentsOf: validateDataValidations())
        return ValidationReport(issues: issues)
    }

    private static func validateSheetName(
        _ trimmed: String,
        sheetIndex: Int,
        forbiddenChars: CharacterSet,
        seenSheetNames: inout Set<String>,
        into issues: inout [ValidationIssue]
    ) {
        if trimmed.isEmpty {
            issues.append(ValidationIssue(
                severity: .error,
                code: "XLSX_EMPTY_SHEET_NAME",
                location: .sheet(sheetIndex),
                message: "Worksheet at index \(sheetIndex) has an empty name."
            ))
            return
        }
        let sheetLoc = ValidationLocation.sheet(sheetIndex, name: trimmed)
        if trimmed.utf16.count > 31 {
            issues.append(ValidationIssue(
                severity: .error,
                code: "XLSX_SHEET_NAME_TOO_LONG",
                location: sheetLoc,
                elementName: trimmed,
                message: "Worksheet name '\(trimmed)' exceeds Excel's 31-character limit."
            ))
        }
        if trimmed.rangeOfCharacter(from: forbiddenChars) != nil
            || trimmed.hasPrefix("'") || trimmed.hasSuffix("'") {
            issues.append(ValidationIssue(
                severity: .error,
                code: "XLSX_INVALID_SHEET_NAME",
                location: sheetLoc,
                elementName: trimmed,
                message: "Worksheet name '\(trimmed)' contains characters disallowed by Excel."
            ))
        }
        let lowerName = trimmed.lowercased()
        if lowerName == "history" {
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

    private static func validateMergedRangesAndTables(
        on sheet: Worksheet,
        sheetLoc: ValidationLocation,
        seenTableNames: inout Set<String>,
        into issues: inout [ValidationIssue]
    ) {
        for idxA in sheet.mergedRanges.indices {
            let a = sheet.mergedRanges[idxA]
            for idxB in (idxA + 1)..<sheet.mergedRanges.count {
                let b = sheet.mergedRanges[idxB]
                let rowsOverlap = a.start.row <= b.end.row && b.start.row <= a.end.row
                let colsOverlap = a.start.column <= b.end.column && b.start.column <= a.end.column
                if rowsOverlap && colsOverlap {
                    issues.append(ValidationIssue(
                        severity: .error,
                        code: "XLSX_OVERLAPPING_MERGES",
                        location: sheetLoc,
                        elementName: sheet.name,
                        message: "Merged ranges \(a) and \(b) overlap on worksheet '\(sheet.name)'."
                    ))
                }
            }
        }
        for idxA in sheet.tables.indices {
            let a = sheet.tables[idxA].range.normalized
            for idxB in (idxA + 1)..<sheet.tables.count {
                let b = sheet.tables[idxB].range.normalized
                let rowsOverlap = a.start.row <= b.end.row && b.start.row <= a.end.row
                let colsOverlap = a.start.column <= b.end.column && b.start.column <= a.end.column
                if rowsOverlap && colsOverlap {
                    let msg = "Tables '\(sheet.tables[idxA].name)' (\(a)) and "
                        + "'\(sheet.tables[idxB].name)' (\(b)) overlap on worksheet '\(sheet.name)'."
                    issues.append(ValidationIssue(
                        severity: .error,
                        code: "XLSX_OVERLAPPING_TABLES",
                        location: sheetLoc,
                        elementName: sheet.tables[idxB].name,
                        message: msg
                    ))
                }
            }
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
            } else if tbl.name.contains(where: { !$0.isLetter && !$0.isNumber && $0 != "_" && $0 != "." })
                || (tbl.name.first?.isNumber == true)
                || CellAddress.parseA1Cell(tbl.name) != nil {
                issues.append(ValidationIssue(
                    severity: .warning,
                    code: "XLSX_TABLE_NAME_SANITIZED",
                    location: sheetLoc,
                    elementName: tbl.name,
                    message: "Table name '\(tbl.name)' will be sanitized to a valid ECMA-376 identifier on save."
                ))
            }
        }
    }

    private static func validateSheetCells(
        on sheet: Worksheet,
        sheetIndex: Int,
        parser: FormulaParser,
        formulaParseErrors: inout [String: String?],
        into issues: inout [ValidationIssue]
    ) {
        for (addr, cell) in sheet.cells {
            let cellLoc = ValidationLocation.sheet(sheetIndex, name: sheet.name, cell: addr.description)
            if let formula = cell.formula, !formula.isEmpty {
                let errMessage: String?
                if let cached = formulaParseErrors[formula] {
                    errMessage = cached
                } else {
                    do {
                        _ = try parser.parse(formula)
                        errMessage = nil
                    } catch {
                        errMessage = String(describing: error)
                    }
                    formulaParseErrors[formula] = errMessage
                }
                if let errMessage {
                    issues.append(ValidationIssue(
                        severity: .error,
                        code: "XLSX_INVALID_FORMULA",
                        location: cellLoc,
                        elementName: "\(sheet.name)!\(addr)",
                        message: "Formula '=\(formula)' failed to parse: \(errMessage)"
                    ))
                }
            }
            if case .error(let errCode) = cell.value {
                issues.append(ValidationIssue(
                    severity: .warning,
                    code: "XLSX_FORMULA_ERROR_VALUE",
                    location: cellLoc,
                    elementName: "\(sheet.name)!\(addr)",
                    message: "Cell evaluates to error value \(errCode)."
                ))
            }
            if let link = cell.hyperlink {
                let lower = link.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                if ["javascript:", "vbscript:", "data:", "file:"].contains(where: lower.hasPrefix) {
                    issues.append(ValidationIssue(
                        severity: .error,
                        code: "XLSX_UNSAFE_HYPERLINK",
                        location: cellLoc,
                        elementName: "\(sheet.name)!\(addr)",
                        message: "Hyperlink uses disallowed URI scheme: \(link)"
                    ))
                }
            }
        }
    }

    private static func validateSheetDrawings(
        on sheet: Worksheet,
        sheetLoc: ValidationLocation,
        limits: SecurityLimits,
        into issues: inout [ValidationIssue]
    ) {
        for drawing in sheet.drawings {
            switch drawing.content {
            case .picture(let asset):
                if !asset.data.isEmpty, (try? asset.inspectMetadata(limits: limits)) == nil {
                    issues.append(ValidationIssue(
                        severity: .error,
                        code: "XLSX_INVALID_IMAGE",
                        location: sheetLoc,
                        elementName: sheet.name,
                        message: "Embedded worksheet picture is malformed or exceeds security limits."
                    ))
                }
            case .chart(let chart):
                if chart.series.isEmpty {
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

    /// Evaluates populated worksheet cells against configured `<dataValidation>` rules.
    public func validateDataValidations() -> [ValidationIssue] {
        var issues: [ValidationIssue] = []
        for (sheetIdx, sheet) in sheets.enumerated() where !sheet.dataValidations.isEmpty {
            for dv in sheet.dataValidations where dv.type != .none && dv.type != .custom {
                let severity: ValidationIssue.Severity = switch dv.errorStyle {
                case .stop: .error
                case .warning: .warning
                case .information: .info
                }
                let allowedListItems = resolveValidationList(dv.formula1, on: sheet)
                for (addr, cell) in sheet.cells.sorted(by: { $0.key < $1.key })
                where dv.ranges.contains(where: { $0.contains(addr) }) {
                    let cellLoc = ValidationLocation.sheet(sheetIdx, name: sheet.name, cell: addr.description)
                    if cell.value == .blank {
                        if !dv.allowBlank {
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
                        let valText = sheet.displayText(at: addr, epoch1904: uses1904DateSystem)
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
        if let range = try? CellRange(cleanRef), range.rowCount * range.columnCount <= 4_096 {
            var items: [String] = []
            for r in range.normalized.start.row...range.normalized.end.row {
                for c in range.normalized.start.column...range.normalized.end.column {
                    let addr = CellAddress(uncheckedRow: r, column: c)
                    items.append(targetSheet.displayText(at: addr, epoch1904: uses1904DateSystem))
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
