import Foundation
import SwiftOfficeCore
import SwiftOfficeRender

extension Workbook {
    /// Replaces multiple placeholder tokens across all worksheets.
    @discardableResult
    public mutating func replaceText(_ replacements: [String: String]) -> Int {
        var total = 0
        for key in replacements.keys.sorted(by: { $0.count > $1.count }) {
            guard !key.isEmpty, let value = replacements[key] else { continue }
            total += replaceText(key, with: value)
        }
        return total
    }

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
        let forbiddenChars = CharacterSet(charactersIn: ":\\/?*[]")

        for (sheetIdx, sheet) in sheets.enumerated() {
            let trimmed = sheet.name
            if trimmed.isEmpty {
                issues.append(ValidationIssue(
                    severity: .error,
                    code: "XLSX_EMPTY_SHEET_NAME",
                    slideIndex: sheetIdx,
                    message: "Worksheet at index \(sheetIdx) has an empty name."
                ))
            } else {
                if trimmed.count > 31 {
                    issues.append(ValidationIssue(
                        severity: .error,
                        code: "XLSX_SHEET_NAME_TOO_LONG",
                        slideIndex: sheetIdx,
                        elementName: trimmed,
                        message: "Worksheet name '\(trimmed)' exceeds Excel's 31-character limit."
                    ))
                }
                if trimmed.rangeOfCharacter(from: forbiddenChars) != nil
                    || trimmed.hasPrefix("'") || trimmed.hasSuffix("'") {
                    issues.append(ValidationIssue(
                        severity: .error,
                        code: "XLSX_INVALID_SHEET_NAME",
                        slideIndex: sheetIdx,
                        elementName: trimmed,
                        message: "Worksheet name '\(trimmed)' contains characters disallowed by Excel."
                    ))
                }
                let lowerName = trimmed.lowercased()
                if !seenSheetNames.insert(lowerName).inserted {
                    issues.append(ValidationIssue(
                        severity: .error,
                        code: "XLSX_DUPLICATE_SHEET_NAME",
                        slideIndex: sheetIdx,
                        elementName: trimmed,
                        message: "Duplicate worksheet name '\(trimmed)' (case-insensitive)."
                    ))
                }
            }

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
                            slideIndex: sheetIdx,
                            elementName: sheet.name,
                            message: "Merged ranges \(a) and \(b) overlap on worksheet '\(sheet.name)'."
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
                        slideIndex: sheetIdx,
                        elementName: tbl.name,
                        message: "Table '\(tbl.name)' is empty or duplicates another table name in the workbook."
                    ))
                }
            }

            let parser = FormulaParser()
            for (addr, cell) in sheet.cells {
                if let formula = cell.formula, !formula.isEmpty {
                    do {
                        _ = try parser.parse(formula)
                    } catch {
                        issues.append(ValidationIssue(
                            severity: .error,
                            code: "XLSX_INVALID_FORMULA",
                            slideIndex: sheetIdx,
                            elementName: "\(sheet.name)!\(addr)",
                            message: "Formula '=\(formula)' failed to parse: \(error)"
                        ))
                    }
                }
                if case .error(let errCode) = cell.value {
                    issues.append(ValidationIssue(
                        severity: .warning,
                        code: "XLSX_FORMULA_ERROR_VALUE",
                        slideIndex: sheetIdx,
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
                            slideIndex: sheetIdx,
                            elementName: "\(sheet.name)!\(addr)",
                            message: "Hyperlink uses disallowed URI scheme: \(link)"
                        ))
                    }
                }
            }

            for drawing in sheet.drawings {
                switch drawing.content {
                case .picture(let asset):
                    if !asset.data.isEmpty, (try? asset.inspectMetadata(limits: limits)) == nil {
                        issues.append(ValidationIssue(
                            severity: .error,
                            code: "XLSX_INVALID_IMAGE",
                            slideIndex: sheetIdx,
                            elementName: sheet.name,
                            message: "Embedded worksheet picture is malformed or exceeds security limits."
                        ))
                    }
                case .chart(let chart):
                    if chart.series.isEmpty {
                        issues.append(ValidationIssue(
                            severity: .warning,
                            code: "XLSX_EMPTY_CHART",
                            slideIndex: sheetIdx,
                            elementName: chart.title ?? sheet.name,
                            message: "Embedded worksheet chart contains no series."
                        ))
                    }
                }
            }
        }

        return ValidationReport(issues: issues)
    }
}
