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
}
