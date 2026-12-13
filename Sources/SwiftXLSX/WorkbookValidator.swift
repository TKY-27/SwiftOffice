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
        let forbiddenChars = CharacterSet(charactersIn: ":\\/?*[]")
        let parser = FormulaParser()
        var formulaParseErrors: [String: String?] = [:]

        for (sheetIdx, sheet) in sheets.enumerated() {
            let sheetLoc = ValidationLocation.sheet(sheetIdx, name: sheet.name)
            let trimmed = sheet.name
            if trimmed.isEmpty {
                issues.append(ValidationIssue(
                    severity: .error,
                    code: "XLSX_EMPTY_SHEET_NAME",
                    location: .sheet(sheetIdx),
                    message: "Worksheet at index \(sheetIdx) has an empty name."
                ))
            } else {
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

            for (addr, cell) in sheet.cells {
                let cellLoc = ValidationLocation.sheet(sheetIdx, name: sheet.name, cell: addr.description)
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

        return ValidationReport(issues: issues)
    }
}
