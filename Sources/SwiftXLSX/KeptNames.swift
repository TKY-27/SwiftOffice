import Foundation
import SwiftOfficeCore

/// Hidden names take part in calculations like all others. Those of Excel itself, such as the print area, do not.
private func merged(_ names: [String: String], with kept: [SwiftOfficeCore.XMLElement]) -> [String: String] {
    var result = names
    for element in kept {
        guard let name = element[attribute: "name"], !name.lowercased().hasPrefix("_xl"), result[name] == nil else { continue }
        let expression = element.textContent.trimmingCharacters(in: .whitespacesAndNewlines)
        if !expression.isEmpty { result[name] = expression }
    }
    return result
}

extension Worksheet {
    /// `definedNames` and the hidden names of the sheet.
    package var allNames: [String: String] { merged(definedNames, with: keptNames) }
}

extension Workbook {
    /// `definedNames` and the hidden names of the workbook.
    package var allNames: [String: String] { merged(definedNames, with: keptNames) }

    /// Whether Excel reads the text as a cell, in the notation `A1` or `R1C1`. Older versions and other programs have
    /// fewer columns, so a name such as `TAX2024` can come from there.
    package static func isReadAsCell(_ name: String) -> Bool {
        var rest = Substring(name.lowercased())
        // Excel also reads `A01`.
        let letters = rest.prefix { $0.isASCII && $0.isLetter }, digits = rest.dropFirst(letters.count)
        if let row = Int(digits), CellAddress.parseA1Cell(letters + String(row)) != nil { return true }
        for letter in ["r", "c"] where rest.hasPrefix(letter) { rest = rest.dropFirst().drop { $0.isASCII && $0.isNumber } }
        return rest.isEmpty && !name.isEmpty
    }

    /// Texts that are longer than Excel can hold. Excel deletes them, or what they belong to, while it repairs the file.
    /// Those that the file had already are left alone.
    func invalidLengths() -> [ValidationIssue] {
        var issues: [ValidationIssue] = []
        for (index, sheet) in sheets.enumerated() {
            let original = sheet.sourcePath.flatMap { source?.originals[$0] }
            func check(_ text: String?, _ limit: Int, _ name: String) {
                guard let text, text.utf16.count > limit else { return }
                issues.append(ValidationIssue(
                    severity: .error, code: "XLSX_TEXT_TOO_LONG", location: .sheet(index, name: sheet.name), elementName: name,
                    message: "\(name) has more than \(limit) UTF-16 units."
                ))
            }
            if original?.dataValidations != sheet.dataValidations {
                for rule in sheet.dataValidations {
                    check(rule.promptTitle, 32, "The title of an input message")
                    check(rule.errorTitle, 32, "The title of an error message")
                    check(rule.prompt, 255, "An input message")
                    check(rule.error, 255, "An error message")
                    if let list = rule.formula1, rule.type == .list, list.hasPrefix("\"") { check(list, 257, "A list of allowed values") }
                }
            }
            if original?.comments != sheet.comments {
                for (address, comment) in sheet.comments { check(comment.text, 32_767, "The note of \(address)") }
            }
            if original?.tables != sheet.tables {
                for table in sheet.tables { table.columnNames.forEach { check($0, 255, "A column name of \(table.name)") } }
            }
        }
        return issues
    }

    /// Names that Excel would delete while it repairs the file. Those that the file had already are left alone.
    func invalidNames() -> [(sheet: Int?, name: String)] {
        let forbidden = CharacterSet(charactersIn: "!\"#$%&'()*+,-/:;<=>@[]^`{|}~").union(.whitespacesAndNewlines)
        func invalid(_ names: [String: String], sheet: Int?) -> [(sheet: Int?, name: String)] {
            let sheetName = sheet.map { index in
                (sheets[index].sourcePath.flatMap { source?.originals[$0]?.name } ?? sheets[index].name).lowercased()
            }
            var seen = Set<String>()
            let found = names.keys.sorted().filter { name in
                let lower = name.lowercased()
                if !seen.insert(lower).inserted { return true }
                if source?.preservedDefinedNameElements[DefinedNameKey(sheetNameLower: sheetName, nameLower: lower)] != nil { return false }
                return name.isEmpty || name.utf16.count > 255 || name.first?.isNumber == true || name.first == "."
                    || name.rangeOfCharacter(from: forbidden) != nil || Self.isReadAsCell(name)
            }
            return found.map { (sheet, $0) }
        }
        return invalid(definedNames, sheet: nil) + sheets.indices.flatMap { invalid(sheets[$0].definedNames, sheet: $0) }
    }
}
