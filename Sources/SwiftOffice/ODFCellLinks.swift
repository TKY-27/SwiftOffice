import Foundation
import SwiftOfficeCore
import SwiftXLSX

extension OpenFormulaConverter {
    static func unquoteSheetToken(_ token: String) -> String {
        if token.count >= 2, token.hasPrefix("'"), token.hasSuffix("'") {
            let body = String(token.dropFirst().dropLast())
            return body.replacingOccurrences(of: "''", with: "'")
        }
        return token
    }

    static func sheetNeedsQuotes(_ name: String) -> Bool {
        guard let first = name.first else { return true }
        if first.isNumber || isValidExcelA1Token(name) { return true }
        for ch in name where !(ch.isLetter || ch.isNumber || ch == "_") {
            return true
        }
        return false
    }

    static func formatExcelSheetName(_ name: String) -> String {
        guard sheetNeedsQuotes(name) else { return name }
        let escaped = name.replacingOccurrences(of: "'", with: "''")
        return "'\(escaped)'"
    }

    static func formatExcel3DSheetRange(_ start: String, _ end: String) -> String {
        if sheetNeedsQuotes(start) || sheetNeedsQuotes(end) {
            let s1 = start.replacingOccurrences(of: "'", with: "''")
            let s2 = end.replacingOccurrences(of: "'", with: "''")
            return "'\(s1):\(s2)'"
        }
        return "\(start):\(end)"
    }

    static func formatODFSheetName(_ name: String, forceQuote: Bool = false) -> String {
        if forceQuote || sheetNeedsQuotes(name) {
            let escaped = name.replacingOccurrences(of: "'", with: "''")
            return "'\(escaped)'"
        }
        return name
    }

    /// The target of a link in OpenDocument for one in Excel: `#Data.B1` for `Data!B1`. A name stays a name.
    static func toOpenLink(_ target: String, sheet: String) -> String {
        guard !Worksheet.isExternalLink(target) else { return target }
        let place = target.hasPrefix("#") ? String(target.dropFirst()) : target
        let bang = place.lastIndex(of: "!")
        let cells = bang.map { String(place[place.index(after: $0)...]) } ?? place
        guard isPlace(cells) else { return "#" + place }
        let owner = bang.map { unquoteSheetToken(String(place[..<$0])) } ?? sheet
        return "#\(formatODFSheetName(owner)).\(cells.replacingOccurrences(of: "$", with: ""))"
    }

    private static func isPlace(_ text: String) -> Bool {
        (try? CellAddress(text)) != nil || (try? CellRange(text)) != nil
    }

    static func toExcelLink(_ target: String) -> String {
        guard target.hasPrefix("#"), let dot = findUnquotedDot(in: target) else { return target }
        let cells = String(target[target.index(after: dot)...])
        guard isPlace(cells) else { return target }
        var sheet = target[target.index(after: target.startIndex)..<dot]
        if sheet.hasPrefix("$") { sheet.removeFirst() }
        // Some programs escape spaces, and a sheet name can also have a percent sign of its own.
        let name = unquoteSheetToken(sheet.removingPercentEncoding ?? String(sheet))
        return name.isEmpty ? "#" + cells : "#\(formatExcelSheetName(name))!\(cells)"
    }
}

extension Workbook {
    /// Names that Excel does not allow. Formulas, names and links follow.
    mutating func renameSheetsForExcel(report: ConversionIssues) {
        var sheets = sheets
        var taken = Set(sheets.map { $0.name.lowercased() })
        var numbers: [String: Int] = [:]
        for index in sheets.indices {
            let old = sheets[index].name
            var clean = old.trimmingCharacters(in: CharacterSet(charactersIn: "'"))
            clean = String(clean.map { "[]:*?/\\\r\n\r\n".contains($0) ? "_" : $0 })
            if clean.isEmpty || clean.lowercased() == "history" { clean += "_" }
            guard clean != old || old.utf16.count > 31 else { continue }
            let short = Self.prefix(of: clean, length: 31)
            var number = numbers[short.lowercased()] ?? 1, name = short
            while !taken.insert(name.lowercased()).inserted {
                number += 1
                name = Self.prefix(of: clean, length: 30 - String(number).count) + "_\(number)"
            }
            numbers[short.lowercased()] = number
            sheets[index].name = name
            report.location = .sheet(index, name: name)
            report.warn(
                "IMPORT_SHEET_RENAMED",
                "The sheet '\(old)' is now called '\(name)'. Excel allows 31 characters, and none of : \\ / ? * [ ]."
            )
        }
        report.location = nil
        self.sheets = sheets
    }

    /// The first characters that fit into `length` UTF-16 units.
    private static func prefix(of text: String, length: Int) -> String {
        var room = length
        return String(text.prefix { character in
            room -= character.utf16.count
            return room >= 0
        })
    }
}
