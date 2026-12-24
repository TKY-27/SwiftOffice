import Foundation
import SwiftOfficeCore
import SwiftXLSX

private typealias XMLElement = SwiftOfficeCore.XMLElement

/// Dates, times and fractions.
extension ODFNumberFormats {
    /// Characters that date formats of Excel have without quotes.
    private static let separators = " $-+()/:.,"

    // MARK: From OpenDocument

    /// `nil` for what Excel cannot show, such as quarters, weeks and the calendars of other countries.
    static func dateSection(_ style: SwiftOfficeCore.XMLElement) -> (color: String, code: String)? {
        let keepsDays = ODFXML.attr(style, "number:truncate-on-overflow", local: "truncate-on-overflow") == "false"
        var language = ODFXML.attr(style, "number:language", local: "language")
        var country = ODFXML.attr(style, "number:country", local: "country")
        var color = "", code = "", fields: [DateToken] = []
        for child in style.elementChildren {
            let name = ODFXML.localName(of: child.name)
            let calendar = ODFXML.attr(child, "number:calendar", local: "calendar") ?? "gregorian"
            switch calendar {
            case "gregorian": break
            case "gengou": (language, country) = ("ja", "JP")
            case "ROC": (language, country) = ("zh", "TW")
            default: return nil
            }
            switch name {
            case "map": continue
            case "text-properties":
                color = excelColor(child)
                continue
            case "text":
                code += literal(Substring(child.textContent), plain: separators)
                continue
            case "am-pm":
                code += "AM/PM"
                fields.append(.amPm(amText: "AM", pmText: "PM"))
                continue
            default: break
            }
            let isFirst = keepsDays && fields.isEmpty, isGregorian = calendar == "gregorian"
            guard let field = field(of: child, isElapsed: isFirst, isGregorian: isGregorian, isJapanese: language == "ja") else {
                return nil
            }
            let letters = String(repeating: field.letter, count: field.count)
            code += isFirst ? "[\(letters)]" : letters
            fields.append(field.token(field.count))
            if name == "seconds", let places = integer(child, "decimal-places"), places > 0 {
                fields.append(.fractionalSecond(min(9, places)))
                code += "." + String(repeating: "0", count: min(9, places))
            }
        }
        // `m` is a month or a minute, depending on its neighbours.
        guard let read = SpreadsheetFormat.dateTokens(in: code)?.tokens.filter({ !isLiteral($0) }), read == fields else { return nil }
        if ODFXML.attr(style, "number:format-source", local: "format-source") == "language" {
            let isInNumbers = fields.contains(.day(1)) || fields.contains(.day(2))
            let hasWords = fields.contains(.month(3)) || fields.contains(.month(4))
            let hasTime = fields.contains(.hour(1)) || fields.contains(.hour(2))
            if ODFXML.hasLocalName(style, "time-style") { return (color, "[$-F400]" + code) }
            if hasWords, !hasTime { return (color, "[$-F800]" + code) }
            if isInNumbers, !hasWords { return (color, SpreadsheetFormat.builtInFormats[hasTime ? 22 : 14] ?? code) }
        }
        if language == nil, ODFXML.attr(style, "number:automatic-order", local: "automatic-order") == "true",
           let place = systemDates.firstIndex(of: code) {
            return (color, SpreadsheetFormat.builtInFormats[[14, 22][place]] ?? code)
        }
        let locale = locales.first { $0.language == language && $0.country == country }
        return (color, (locale.map { "[$-" + String($0.id, radix: 16, uppercase: true) + "]" } ?? "") + code)
    }

    /// The letter of an element in Excel, how often it stands there, and what it means.
    private static func field(
        of element: XMLElement, isElapsed: Bool, isGregorian: Bool, isJapanese: Bool
    ) -> (letter: String, count: Int, token: (Int) -> DateToken)? {
        let isLong = ODFXML.attr(element, "number:style", local: "style") == "long", count = isLong ? 2 : 1
        switch ODFXML.localName(of: element.name) {
        case "day": return ("d", count, DateToken.day)
        case "month":
            let isText = ODFXML.attr(element, "number:textual", local: "textual") == "true"
            return ("m", count + (isText ? 2 : 0), DateToken.month)
        case "year": return isGregorian ? ("y", count * 2, DateToken.year) : ("e", count, DateToken.eraYear)
        case "era": return ("g", isLong ? 3 : 1, DateToken.eraName)
        case "day-of-week": return isJapanese ? ("a", count + 2, DateToken.japaneseWeekday) : ("d", count + 2, DateToken.day)
        case "hours": return ("h", count, { isElapsed ? .elapsedHours($0) : .hour($0) })
        case "minutes": return ("m", count, { isElapsed ? .elapsedMinutes($0) : .minute($0) })
        case "seconds": return ("s", count, { isElapsed ? .elapsedSeconds($0) : .second($0) })
        default: return nil
        }
    }

    private static func isLiteral(_ token: DateToken) -> Bool {
        switch token {
        case .literal, .padding, .repeatFill: true
        default: false
        }
    }

    static func excelFraction(_ fraction: SwiftOfficeCore.XMLElement) -> String {
        func digits(_ name: String) -> Int { max(1, min(9, integer(fraction, name) ?? 1)) }
        let whole = integer(fraction, "min-integer-digits").map { $0 > 0 ? String(repeating: "0", count: min(30, $0)) + " " : "# " } ?? ""
        // Digits that LibreOffice shows as zeros have an attribute of its own.
        let zeros = fraction.attributes.first { $0.hasLocalName("zeros-numerator-digits") }.flatMap { Int($0.value) } ?? 0
        let above = digits("min-numerator-digits"), filled = max(0, min(above, zeros))
        var below = String(repeating: "?", count: digits("min-denominator-digits"))
        if let value = integer(fraction, "denominator-value"), value > 0 { below = String(value) }
        return whole + String(repeating: "?", count: above - filled) + String(repeating: "0", count: filled) + "/" + below
    }

    // MARK: To OpenDocument

    /// The formats 14 and 22 of Excel put day, month and year in the order of the region. So does `number:automatic-order`.
    static func systemDate(_ format: String) -> Section? {
        guard let place = [14, 22].firstIndex(where: { SpreadsheetFormat.builtInFormats[$0] == format }) else { return nil }
        guard var section = dateSection(systemDates[place]) else { return nil }
        section.attributes = ["number:automatic-order": "true"]
        return section
    }

    private static let systemDates = ["mm/dd/yyyy", "mm/dd/yyyy hh:mm"]

    static func dateSection(_ text: String) -> Section? {
        guard let (tokens, language) = SpreadsheetFormat.dateTokens(in: text) else { return nil }
        var section = Section()
        brackets(in: text).forEach { bracket in
            if !bracket.hasPrefix("$") { read(bracket: bracket, into: &section) }
        }
        let id = language.flatMap { Int($0, radix: 16) }.map { $0 & 0xFFFF }
        var locale = locales.first { $0.id == id || language?.hasPrefix("\($0.language)-\($0.country)") == true }
        section.kind = "time"
        for token in tokens {
            func add(_ name: String, isLong: Bool, _ more: [String: String] = [:]) {
                let long = isLong ? ["number:style": "long"] : [:]
                section.elements.append(XMLElement(odfName: "number:" + name, long.merging(more) { $1 }))
            }
            switch token {
            case .literal(let words): section.add(words)
            case .padding: section.add(" ")
            case .repeatFill: break
            case .day(let count): add(count < 3 ? "day" : "day-of-week", isLong: count == 2 || count > 3)
            case .month(let count):
                add("month", isLong: count == 2 || count == 4, count > 2 ? ["number:textual": "true"] : [:])
            case .year(let count): add("year", isLong: count > 2)
            case .japaneseWeekday(let count):
                locale = locale ?? locales.first { $0.language == "ja" }
                add("day-of-week", isLong: count > 3)
            case .eraName(let count):
                guard let calendar = locale.flatMap({ calendars[$0.language + $0.country] }) else { return nil }
                add("era", isLong: count > 2, ["number:calendar": calendar])
            case .eraYear(let count):
                // Elsewhere it is the usual year.
                let calendar = locale.flatMap { calendars[$0.language + $0.country] }
                add("year", isLong: calendar == nil || count > 1, calendar.map { ["number:calendar": $0] } ?? [:])
            case .hour(let count), .elapsedHours(let count): add("hours", isLong: count > 1)
            case .minute(let count), .elapsedMinutes(let count): add("minutes", isLong: count > 1)
            case .second(let count), .elapsedSeconds(let count): add("seconds", isLong: count > 1)
            case .fractionalSecond(let count):
                guard let last = section.elements.indices.last, section.elements[last].name == "number:seconds" else { return nil }
                section.elements[last][attribute: "number:decimal-places"] = String(count)
            case .amPm: add("am-pm", isLong: false)
            }
            switch token {
            case .day, .month, .year, .japaneseWeekday, .eraName, .eraYear: section.kind = "date"
            case .elapsedHours, .elapsedMinutes, .elapsedSeconds: section.attributes["number:truncate-on-overflow"] = "false"
            default: break
            }
        }
        if section.kind == "date" { section.attributes = [:] }
        if let locale { section.attributes.merge(["number:language": locale.language, "number:country": locale.country]) { $1 } }
        // The long date and the time of the system.
        if id == 0xF800 { section.attributes = ["number:automatic-order": "true", "number:format-source": "language"] }
        if id == 0xF400 { section.attributes = ["number:format-source": "language"] }
        return section
    }

    /// A time such as `PT33H45M22S` for a cell that shows one and no day. Excel has a February 29 in 1900, so the days before
    /// it have other numbers in OpenDocument, and as a date the time would be 24 hours longer.
    static func duration(of cell: Cell) -> String? {
        guard case .date(let date) = cell.value, let format = cell.style.numberFormat,
              dateSection(SpreadsheetFormat.sections(of: format)[0])?.kind == "time" else { return nil }
        let serial = ExcelDateEngine.dateToSerial(date, uses1904: false)
        guard (0..<60).contains(serial) else { return nil }
        let milliseconds = Int((serial * 86_400_000).rounded()), rest = milliseconds % 60_000
        let seconds = rest % 1_000 == 0 ? String(rest / 1_000) : String(Double(rest) / 1_000)
        return "PT\(milliseconds / 3_600_000)H\(milliseconds / 60_000 % 60)M\(seconds)S"
    }

    private static let calendars = ["jaJP": "gengou", "zhTW": "ROC"]

    /// The contents of the brackets outside of quotes.
    private static func brackets(in text: String) -> [Substring] {
        var result: [Substring] = [], rest = Substring(text)
        while let character = rest.popFirst() {
            switch character {
            case "\"": rest = rest.drop { $0 != "\"" }.dropFirst()
            case "\\", "_", "*": rest = rest.dropFirst()
            case "[":
                result.append(rest.prefix { $0 != "]" })
                rest = rest.drop { $0 != "]" }.dropFirst()
            default: break
            }
        }
        return result
    }

    /// The fraction that `text` begins with, such as `# ??/??` or `# ?/8`, and its length.
    static func openFraction(_ text: String) -> (element: SwiftOfficeCore.XMLElement, length: Int)? {
        let first = text.prefix { "0#?,".contains($0) }
        var rest = text.dropFirst(first.count), above = first, whole: Substring?
        if rest.first != "/" {
            guard let space = ["\\ ", "\" \"", " "].first(where: rest.hasPrefix) else { return nil }
            rest = rest.dropFirst(space.count)
            (whole, above) = (first, rest.prefix { "0#?".contains($0) })
            rest = rest.dropFirst(above.count)
        }
        let below = rest.dropFirst().prefix { "0#?123456789".contains($0) }
        guard rest.first == "/", !above.isEmpty, !below.isEmpty, below.count < 10 else { return nil }
        var attributes = ["number:min-numerator-digits": String(above.count)]
        if let whole { attributes["number:min-integer-digits"] = String(whole.filter { $0 == "0" }.count) }
        if let value = Int(below), value > 0 {
            attributes["number:denominator-value"] = String(value)
        } else {
            attributes["number:min-denominator-digits"] = String(below.count)
            attributes["number:max-denominator-value"] = String(repeating: "9", count: below.count)
        }
        return (XMLElement(odfName: "number:fraction", attributes), text.count - rest.count + 1 + below.count)
    }
}
