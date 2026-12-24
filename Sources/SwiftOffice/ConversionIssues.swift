import Foundation
import SwiftOfficeCore
import SwiftXLSX

/// Each conversion owns its collector. Repeated losses of the same kind on a sheet need only one warning.
final class ConversionIssues {
    var location: DocumentLocation?
    private var seen = Set<ValidationIssue>()
    private(set) var issues: [ValidationIssue] = []

    func warn(_ code: String, _ message: String, severity: ValidationIssue.Severity = .warning) {
        let issue = ValidationIssue(severity: severity, code: code, location: location, message: message)
        if seen.insert(issue).inserted { issues.append(issue) }
    }

    func dropped(_ content: String) {
        warn("IMPORT_CONTENT_DROPPED", "\(content) could not be imported.")
    }

    func include(_ issues: [ValidationIssue]) {
        for issue in issues where seen.insert(issue).inserted { self.issues.append(issue) }
    }

    func legacyFormulas(in book: Workbook) {
        for (index, sheet) in book.sheets.enumerated()
            where sheet.cells.values.contains(where: { $0.lostLegacyFormula && $0.formula == nil }) {
            location = .sheet(index, name: sheet.name)
            warn("XLSX_LEGACY_FORMULA_LOST", "Some formulas could not be translated. Only their cached results were imported.")
        }
        location = nil
    }

    func delimited(_ book: Workbook, first: Worksheet) {
        if book.sheets.count > 1 { warn("CSV_FIRST_SHEET_ONLY", "Only the first worksheet is written.") }
        location = .sheet(0, name: first.name)
        if first.cells.values.contains(where: { $0.formula != nil }) {
            warn("CSV_FORMULAS_AS_VALUES", "Formulas become their results.")
        }
        if !first.comments.isEmpty || !first.drawings.isEmpty || !first.tables.isEmpty || !first.mergedRanges.isEmpty
            || !first.dataValidations.isEmpty || !first.conditionalFormats.isEmpty || first.freezePane != nil
            || !first.definedNames.isEmpty || !book.definedNames.isEmpty || !first.sparklineGroups.isEmpty
            || !first.hiddenColumns.isEmpty || !first.hiddenRows.isEmpty || first.autoFilterRange != nil
            || !book.pivotTables.isEmpty || first.cells.values.contains(where: {
                $0.hyperlink != nil || $0.style != CellStyle() || $0.richTextSI != nil || $0.phoneticText != nil
            }) {
            warn("CSV_CONTENT_DROPPED", "Only cell values are written. Formatting and worksheet objects are lost.")
        }
    }
}

extension OfficeDocument {
    package var importIssues: [ValidationIssue] {
        switch self {
        case .word(let doc): doc.importIssues
        case .spreadsheet(let book): book.importIssues
        case .presentation(let deck): deck.importIssues
        }
    }

    /// Warnings for conversion to an editable format. This runs the writer and can cost as much as a save.
    /// A conversion that would throw gives the error `CONVERSION_FAILED` with the reason. Input passwords are not part of the
    /// document model.
    public func conversionIssues(to format: OfficeSaveFormat) -> [ValidationIssue] {
        let report = ConversionIssues()
        do {
            _ = try convertData(to: format.rawValue, password: nil, report: report)
        } catch {
            report.location = nil
            report.warn("CONVERSION_FAILED", (error as? OfficeError)?.description ?? error.localizedDescription, severity: .error)
        }
        return report.issues
    }

    package func conversion(to target: String, password: String?) throws -> (data: Data, issues: [ValidationIssue]) {
        let report = ConversionIssues()
        let data = try convertData(to: target, password: password, report: report)
        return (data, report.issues)
    }
}
