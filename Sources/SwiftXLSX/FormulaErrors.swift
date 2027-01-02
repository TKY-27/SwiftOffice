import SwiftOfficeCore

/// A formula whose result is an error. See `Workbook.formulaErrors()`.
public struct FormulaError: Sendable, Hashable, Codable {
    /// The worksheet and the cell.
    public let location: DocumentLocation
    /// Without `=`.
    public let formula: String
    public let error: ExcelError
    /// Functions in the formula that SwiftOffice does not know. Excel can know them, and it calculates the formula when it
    /// opens the file.
    public let unknownFunctions: [String]
}

extension Workbook {
    /// Every formula whose result is an error, in the order of sheets, rows and columns. Call `recalculate()` first.
    ///
    /// ```swift
    /// workbook.recalculate()
    /// for problem in workbook.formulaErrors() {
    ///     print(problem.location, problem.error.rawValue, problem.unknownFunctions)
    /// }
    /// ```
    public func formulaErrors() -> [FormulaError] {
        sheets.enumerated().flatMap { index, sheet in
            let names = Set((Array(definedNames.keys) + Array(sheet.definedNames.keys)).map { $0.uppercased() })
            return sheet.cells.compactMap { address, cell -> (CellAddress, FormulaError)? in
                guard let formula = cell.formula, case .error(let error) = cell.value else { return nil }
                return (address, FormulaError(
                    location: .sheet(index, name: sheet.name, cell: address.description), formula: formula, error: error,
                    unknownFunctions: error == .name ? Self.unknownFunctions(in: formula, except: names) : []
                ))
            }.sorted { $0.0 < $1.0 }.map(\.1)
        }
    }

    private static func unknownFunctions(in formula: String, except names: Set<String>) -> [String] {
        guard let tokens = try? FormulaLexer().tokenize(formula) else { return [] }
        var seen: Set<String> = []
        return tokens.compactMap { token in
            guard case .functionName(let raw) = token else { return nil }
            let name = ExcelNameNormalizer.normalizeFunctionName(raw)
            guard FunctionDomain(name) == .unknown, !names.contains(name), seen.insert(name).inserted else { return nil }
            return name
        }
    }
}
