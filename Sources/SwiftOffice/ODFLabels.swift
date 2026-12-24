import Foundation
import SwiftOfficeCore
import SwiftXLSX

extension OpenFormulaConverter {
    /// Calc's automatic labels are contextual. Resolve unique row and column headings only after
    /// the entire sheet is available, including labels below the formula and repeated cells.
    static func resolveLabels(in sheet: inout Worksheet) {
        let candidates = sheet.cells.compactMap { address, cell in
            cell.formula?.contains("'") == true ? address : nil
        }
        guard !candidates.isEmpty else { return }
        var headings: [String: CellAddress] = [:]
        var ambiguous: Set<String> = []
        for (address, cell) in sheet.cells where address.row == 1 || address.column == 1 {
            guard cell.formula == nil, case .text(let name) = cell.value, !name.isEmpty else { continue }
            if headings.updateValue(address, forKey: name) != nil { ambiguous.insert(name) }
        }
        for name in ambiguous { headings.removeValue(forKey: name) }
        let parser = FormulaParser()
        for address in candidates {
            guard let original = sheet.cells[address]?.formula else { continue }
            let updated = resolveLabels(original, at: address, headings: headings, sheet: sheet)
            if updated == original { continue }
            if let updated, (try? parser.parse(updated)) != nil {
                let range = sheet.cells[address]?.legacyArrayRange
                sheet.cells[address]?.formula = updated
                sheet.cells[address]?.legacyArrayRange = range
                sheet.cells[address]?.usesImplicitIntersection = range == nil
            } else {
                sheet.cells[address]?.formula = nil
                sheet.cells[address]?.lostLegacyFormula = true
            }
        }
    }

    private static func resolveLabels(
        _ formula: String, at address: CellAddress, headings: [String: CellAddress], sheet: Worksheet
    ) -> String? {
        let chars = Array(formula)
        var output = ""
        var quoted = false
        var i = 0
        while i < chars.count {
            if chars[i] == "\"" { quoted.toggle() }
            guard !quoted, chars[i] == "'" else {
                output.append(chars[i])
                i += 1
                continue
            }
            let start = i
            guard let label = quotedName(chars, at: &i) else { return nil }
            if i < chars.count, chars[i] == "!", i + 1 == chars.count || chars[i + 1] != "!" {
                output += chars[start..<i]
                continue
            }
            guard let heading = headings[label] else { return nil }
            let target: CellAddress
            if i + 1 < chars.count, chars[i] == "!", chars[i + 1] == "!" {
                i += 2
                guard let other = quotedName(chars, at: &i), let second = headings[other],
                      heading.row == 1, second.column == 1 else { return nil }
                target = CellAddress(uncheckedRow: second.row, column: heading.column)
            } else if output.suffix(6).uppercased() == "INDEX(" {
                guard heading.column == 1, heading.row > 1 else { return nil }
                var end = 1
                while end < CellAddress.maxColumn, let cell = sheet[heading.row, end + 1], cell.value != .blank { end += 1 }
                guard end > 1 else { return nil }
                let last = CellAddress(uncheckedRow: heading.row, column: end)
                output += "B\(heading.row):\(last)"
                continue
            } else if output.last == "(" || output.last == "," {
                // A function may consume a range instead of the intersecting cell.
                return nil
            } else if heading.row == 1, address.row > 1 {
                // A1 can be a row or a column label. Require neighboring column headings.
                if heading.column == 1, sheet[1, 2]?.value.stringValue == nil { return nil }
                target = CellAddress(uncheckedRow: address.row, column: heading.column)
            } else if heading.column == 1, address.column > 1 {
                target = CellAddress(uncheckedRow: heading.row, column: address.column)
            } else {
                return nil
            }
            guard target != address, sheet.cells[target] != nil else { return nil }
            output += target.description
        }
        return output
    }

    static func quotedName(_ chars: [Character], at index: inout Int) -> String? {
        guard index < chars.count, chars[index] == "'" else { return nil }
        index += 1
        var value = ""
        while index < chars.count {
            let ch = chars[index]
            index += 1
            if ch == "'" {
                guard index < chars.count, chars[index] == "'" else { return value }
                index += 1
            }
            value.append(ch)
        }
        return nil
    }
}
