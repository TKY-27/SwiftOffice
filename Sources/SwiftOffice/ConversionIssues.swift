import Foundation
import SwiftOfficeCore
import SwiftXLSX

/// A warning or error reported during import or conversion.
public typealias ConversionIssue = ValidationIssue

/// Converted bytes and the issues collected while writing them.
public struct ConversionResult: Sendable {
    public let data: Data
    public let issues: [ConversionIssue]
}

/// Each conversion owns its collector. Repeated losses of the same kind on a sheet need only one warning.
final class ConversionIssues {
    var location: DocumentLocation?
    private var seen = Set<ValidationIssue>()
    private(set) var issues: [ValidationIssue] = []

    func warn(_ code: String, _ message: String, severity: ValidationIssue.Severity = .warning) {
        let issue = ValidationIssue(severity: severity, code: code, location: location, message: message)
        if seen.insert(issue).inserted { issues.append(issue) }
    }

    func formatting(_ feature: String) {
        warn("ODF_FORMATTING_DROPPED", "\(feature) cannot be preserved in OpenDocument.")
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

    /// `chosen` is `nil` when the caller did not name a worksheet, so the first one is written.
    func delimited(_ book: Workbook, chosen: Int?, losses: DelimitedTextLosses) {
        let index = chosen ?? 0
        let sheet = book.sheets[index]
        if chosen == nil, book.sheets.count > 1 { warn("CSV_FIRST_SHEET_ONLY", "Only the first worksheet is written.") }
        location = .sheet(index, name: sheet.name)
        if sheet.cells.values.contains(where: { $0.formula != nil }) {
            warn("CSV_FORMULAS_AS_VALUES", "Formulas become their results.")
        }
        if !sheet.comments.isEmpty || !sheet.drawings.isEmpty || !sheet.tables.isEmpty || !sheet.mergedRanges.isEmpty
            || !sheet.dataValidations.isEmpty || !sheet.conditionalFormats.isEmpty || sheet.freezePane != nil
            || !sheet.definedNames.isEmpty || !book.definedNames.isEmpty || !sheet.sparklineGroups.isEmpty
            || !sheet.hiddenColumns.isEmpty || !sheet.hiddenRows.isEmpty || sheet.autoFilterRange != nil
            || !book.pivotTables.isEmpty || sheet.cells.values.contains(where: {
                $0.hyperlink != nil || $0.hasOwnFormatting || $0.richTextSI != nil || $0.phoneticText != nil
            }) {
            warn("CSV_CONTENT_DROPPED", "Only cell values are written. Formatting and worksheet objects are lost.")
        }
        func report(_ code: String, _ cells: DelimitedTextLosses.Cells, _ message: String) {
            guard let address = cells.first else { return }
            location = .sheet(index, name: sheet.name, cell: address.description)
            warn(code, "\(cells.count) cell\(cells.count == 1 ? "" : "s"), first \(address): \(message)")
        }
        report("CSV_TYPE_CHANGED", losses.changedType, "the text reads as another type, such as a number for the text 12.")
        report("CSV_TEXT_ESCAPED", losses.protectedText, "text that looks like a formula gets an apostrophe in front.")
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
        issues(convertingTo: format.rawValue)
    }

    /// The same for every name that `FormatName` knows.
    package func conversionIssues(toNamed name: String) throws -> [ValidationIssue] {
        issues(convertingTo: try FormatName.canonical(name))
    }

    private func issues(convertingTo format: String) -> [ValidationIssue] {
        let report = ConversionIssues()
        do {
            _ = try convertData(to: format, password: nil, report: report)
        } catch {
            report.location = nil
            report.warn("CONVERSION_FAILED", (error as? OfficeError)?.description ?? error.localizedDescription, severity: .error)
        }
        return report.issues
    }

    /// Converts once and returns both the output and any warnings. See `convertData(to:password:)` for errors.
    public func conversion(to format: OfficeSaveFormat, password: String? = nil) throws -> ConversionResult {
        try conversion(to: format.rawValue, password: password)
    }

    package func conversion(
        to target: String, password: String?, options: TextFileOptions = TextFileOptions()
    ) throws -> ConversionResult {
        let report = ConversionIssues()
        let data = try convertData(to: target, password: password, options: options, report: report)
        return ConversionResult(data: data, issues: report.issues)
    }
}
