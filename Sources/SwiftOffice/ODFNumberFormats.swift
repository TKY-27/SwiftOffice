import Foundation
import SwiftOfficeCore
import SwiftXLSX

private typealias XMLElement = SwiftOfficeCore.XMLElement

/// Number formats of Excel, such as `#,##0.00 [$€-407]`, and the data styles of OpenDocument that say the same.
enum ODFNumberFormats {
    /// The number that Excel has for a language and country, and the currency that is meant when a style names none.
    static let locales: [(id: Int, language: String, country: String, currency: String)] = [
        (0x409, "en", "US", "$"), (0x809, "en", "GB", "£"), (0xC09, "en", "AU", "$"), (0x1009, "en", "CA", "$"),
        (0x1409, "en", "NZ", "$"), (0x1809, "en", "IE", "€"), (0x1C09, "en", "ZA", "R"), (0x4009, "en", "IN", "₹"),
        (0x4809, "en", "SG", "$"), (0x3409, "en", "PH", "₱"), (0x407, "de", "DE", "€"), (0xC07, "de", "AT", "€"),
        (0x807, "de", "CH", "CHF"), (0x1007, "de", "LU", "€"), (0x40C, "fr", "FR", "€"), (0x80C, "fr", "BE", "€"),
        (0xC0C, "fr", "CA", "$"), (0x100C, "fr", "CH", "CHF"), (0x140C, "fr", "LU", "€"), (0x410, "it", "IT", "€"),
        (0x810, "it", "CH", "CHF"), (0xC0A, "es", "ES", "€"), (0x80A, "es", "MX", "$"), (0x2C0A, "es", "AR", "$"),
        (0x340A, "es", "CL", "$"), (0x240A, "es", "CO", "$"), (0x280A, "es", "PE", "S/"), (0x403, "ca", "ES", "€"),
        (0x42D, "eu", "ES", "€"), (0x456, "gl", "ES", "€"), (0x413, "nl", "NL", "€"), (0x813, "nl", "BE", "€"),
        (0x816, "pt", "PT", "€"), (0x416, "pt", "BR", "R$"), (0x406, "da", "DK", "kr."), (0x414, "nb", "NO", "kr"),
        (0x41D, "sv", "SE", "kr"), (0x81D, "sv", "FI", "€"), (0x40B, "fi", "FI", "€"), (0x40F, "is", "IS", "kr."),
        (0x415, "pl", "PL", "zł"), (0x405, "cs", "CZ", "Kč"), (0x41B, "sk", "SK", "€"), (0x424, "sl", "SI", "€"),
        (0x40E, "hu", "HU", "Ft"), (0x418, "ro", "RO", "RON"), (0x408, "el", "GR", "€"), (0x41A, "hr", "HR", "€"),
        (0x425, "et", "EE", "€"), (0x426, "lv", "LV", "€"), (0x427, "lt", "LT", "€"), (0x41F, "tr", "TR", "₺"),
        (0x419, "ru", "RU", "₽"), (0x422, "uk", "UA", "₴"), (0x411, "ja", "JP", "¥"), (0x412, "ko", "KR", "₩"),
        (0x804, "zh", "CN", "¥"), (0x404, "zh", "TW", "NT$"), (0xC04, "zh", "HK", "HK$"), (0x439, "hi", "IN", "₹"),
        (0x40D, "he", "IL", "₪"), (0x41E, "th", "TH", "฿"), (0x42A, "vi", "VN", "₫"), (0x421, "id", "ID", "Rp"),
        (0x43E, "ms", "MY", "RM")
    ]
    private static let colors = [
        "Black": "#000000", "Blue": "#0000ff", "Cyan": "#00ffff", "Green": "#00ff00", "Magenta": "#ff00ff", "Red": "#ff0000",
        "White": "#ffffff", "Yellow": "#ffff00"
    ]
    /// The most that Excel stores.
    private static let maxLength = 255

    // MARK: From OpenDocument

    static let styles: Set<String> = ["number-style", "currency-style", "percentage-style", "text-style", "date-style", "time-style"]

    /// The format of a data style. `styles` holds those that its conditions name.
    static func excelFormat(of style: SwiftOfficeCore.XMLElement, styles: [String: SwiftOfficeCore.XMLElement]) -> String {
        let own = section(style), base = own.map { $0.color + $0.code } ?? plain(style)
        var parts: [(condition: String, color: String, code: String)] = []
        for map in style.elementChildren where ODFXML.hasLocalName(map, "map") {
            guard parts.count < 4, let rule = ODFXML.attr(map, "style:condition", local: "condition"),
                  let name = ODFXML.attr(map, "style:apply-style-name", local: "apply-style-name"),
                  let part = styles[name].flatMap(section) else { continue }
            let condition = rule.filter { !$0.isWhitespace }.replacingOccurrences(of: "value()", with: "")
            parts.append((condition.replacingOccurrences(of: "!=", with: "<>"), part.color, part.code))
        }
        let result: String
        let formats = Dictionary(parts.map { ($0.condition, $0.color + $0.code) }) { first, _ in first }
        if parts.count == 1, let positive = formats[">=0"] {
            result = [positive, base].joined(separator: ";")
        } else if parts.count >= 2, let positive = formats[">0"], let negative = formats["<0"] {
            let isText = ODFXML.hasLocalName(style, "text-style")
            result = ([positive, negative] + (isText ? [formats["=0"] ?? positive, base] : [base])).joined(separator: ";")
        } else if parts.count == 1, ODFXML.hasLocalName(style, "text-style"), let all = parts[0].condition.split(separator: "<=").first,
                  Double(all).map({ $0 > 1e300 }) == true {
            // LibreOffice writes `0.0;@` as a style for text and one for all numbers.
            result = parts[0].color + parts[0].code + ";" + base
        } else if (1...2).contains(parts.count), parts.allSatisfy({ isCondition($0.condition) }) {
            result = (parts.map { "\($0.color)[\($0.condition)]\($0.code)" } + [base]).joined(separator: ";")
        } else {
            result = base
        }
        return result.utf16.count <= maxLength ? result : base.utf16.count <= maxLength ? base : plain(style)
    }

    /// Only the digits, for styles with other content such as fractions.
    private static func plain(_ style: XMLElement) -> String {
        let isPercentage = ODFXML.hasLocalName(style, "percentage-style")
        let number = style.elementChildren.first { ODFXML.hasLocalName($0, "number") }
        return (number.map { digits($0, isPercentage: true) } ?? "0") + (isPercentage ? "%" : "")
    }

    private static func isCondition(_ text: String) -> Bool {
        let number = text.drop { "<>=".contains($0) }, comparison = text.dropLast(number.count)
        return ["<", ">", "<=", ">=", "=", "<>"].contains(String(comparison)) && Double(number)?.isFinite == true
    }

    private static func section(_ style: XMLElement) -> (color: String, code: String)? {
        if ODFXML.hasLocalName(style, "date-style") { return dateSection(style) ?? ("", "yyyy-mm-dd") }
        if ODFXML.hasLocalName(style, "time-style") { return dateSection(style) ?? ("", "hh:mm:ss") }
        let isPercentage = ODFXML.hasLocalName(style, "percentage-style")
        var color = "", result = ""
        for child in style.elementChildren {
            switch ODFXML.localName(of: child.name) {
            case "map": break
            case "text-properties": color = excelColor(child)
            case "text":
                let pieces = child.textContent.split(separator: "%", omittingEmptySubsequences: false).map { literal($0) }
                result += pieces.joined(separator: isPercentage ? "%" : "\\%")
            case "fill-character": result += child.textContent.first.map { "*\($0)" } ?? ""
            case "text-content": result += "@"
            case "number": result += digits(child, isPercentage: isPercentage)
            case "scientific-number":
                let exponent = max(1, min(10, integer(child, "min-exponent-digits") ?? 2))
                result += digits(child, isPercentage: true) + "E+" + String(repeating: "0", count: exponent)
            case "fraction": result += excelFraction(child)
            case "currency-symbol": result += currency(child, in: style)
            default: return nil
            }
        }
        return (color, result)
    }

    static func excelColor(_ properties: SwiftOfficeCore.XMLElement) -> String {
        let value = ODFXML.attr(properties, "fo:color", local: "color")?.lowercased()
        return colors.first { $0.value == value }.map { "[\($0.key)]" } ?? ""
    }

    /// Excel writes the characters in `plain` without quotes.
    static func literal(_ text: Substring, plain: String = " $-+()") -> String {
        if text.allSatisfy(plain.contains) { return String(text) }
        if text.count == 1 || text.contains("\"") { return text.map { "\\\($0)" }.joined() }
        return "\"\(text)\""
    }

    static func integer(_ element: SwiftOfficeCore.XMLElement, _ name: String) -> Int? {
        ODFXML.attr(element, "number:" + name, local: name).flatMap(Int.init)
    }

    private static func digits(_ number: XMLElement, isPercentage: Bool) -> String {
        let places = integer(number, "decimal-places"), whole = integer(number, "min-integer-digits")
        let isGrouped = ODFXML.attr(number, "number:grouping", local: "grouping") == "true"
        // LibreOffice writes its standard format in this way.
        if places == nil, whole ?? 1 <= 1, !isGrouped, !isPercentage { return "General" }
        let decimals = max(0, min(30, places ?? 0)), zeros = max(0, min(30, whole ?? 1))
        let fixed = max(0, min(decimals, integer(number, "min-decimal-places") ?? decimals))
        // LibreOffice writes `??` as two digits that can be blank.
        let blank = number.attributes.first { $0.hasLocalName("max-blank-integer-digits") }.flatMap { Int($0.value) } ?? 0
        if !isGrouped, blank > 0, blank <= zeros, decimals == 0 {
            return String(repeating: "?", count: blank) + String(repeating: "0", count: zeros - blank)
        }
        var result = zeros == 0 ? "#" : String(repeating: "0", count: zeros)
        if isGrouped {
            let all = String(repeating: "#", count: max(0, 4 - zeros)) + String(repeating: "0", count: zeros)
            result = all.enumerated().map { index, digit in
                let rest = all.count - index
                return index > 0 && rest % 3 == 0 ? ",\(digit)" : String(digit)
            }.joined()
        }
        if decimals > 0 {
            result += "." + String(repeating: "0", count: fixed) + String(repeating: "#", count: decimals - fixed)
        }
        var factor = ODFXML.attr(number, "number:display-factor", local: "display-factor").flatMap(Double.init) ?? 1
        while factor >= 1_000, factor <= 1e12 {
            result += ","
            factor /= 1_000
        }
        return result
    }

    private static func currency(_ symbol: XMLElement, in style: XMLElement) -> String {
        func attribute(_ name: String) -> String? {
            ODFXML.attr(symbol, "number:" + name, local: name) ?? ODFXML.attr(style, "number:" + name, local: name)
        }
        let locale = locales.first { $0.language == attribute("language") && $0.country == attribute("country") }
        let text = symbol.textContent.filter { !"[]-;\"".contains($0) }
        let sign = text.isEmpty ? locale?.currency ?? "$" : text
        return "[$\(sign)\(locale.map { "-" + String($0.id, radix: 16, uppercase: true) } ?? "")]"
    }

    // MARK: To OpenDocument

    struct Section {
        var elements: [SwiftOfficeCore.XMLElement] = []
        var condition: String?
        var kind = "number"
        /// Of the style, such as its language.
        var attributes: [String: String] = [:]

        mutating func add(_ text: String) {
            if let last = elements.last, last.name == "number:text" {
                elements[elements.count - 1] = .odfText("number:text", [:], last.textContent + text)
            } else {
                elements.append(.odfText("number:text", [:], text))
            }
        }
    }

    /// The data styles for a format, with the one called `name` last. `nil` for digits in several groups.
    static func dataStyles(for format: String, name: String) -> [SwiftOfficeCore.XMLElement]? {
        // The fourth section is for text, which has no style of its own here.
        var sections: [Section] = []
        for text in SpreadsheetFormat.sections(of: format).prefix(3) {
            guard let section = systemDate(format) ?? dateSection(text) ?? parse(text) else { return nil }
            sections.append(section)
        }
        if sections.count > 1, sections.last?.kind == "text" { sections.removeLast() }
        guard let base = sections.last else { return nil }
        let others = sections.dropLast()
        let usual = others.count == 1 ? [">=0"] : [">0", "<0"]
        var styles: [XMLElement] = []
        var maps: [XMLElement] = []
        for (index, section) in others.enumerated() {
            let part = "\(name)P\(index)"
            styles.append(XMLElement(
                odfName: "number:\(section.kind)-style",
                section.attributes.merging(["style:name": part, "style:volatile": "true"]) { $1 }, elements: section.elements
            ))
            maps.append(XMLElement(odfName: "style:map", [
                "style:condition": "value()" + (section.condition ?? usual[index]), "style:apply-style-name": part
            ]))
        }
        styles.append(XMLElement(
            odfName: "number:\(base.kind)-style", base.attributes.merging(["style:name": name]) { $1 }, elements: base.elements + maps
        ))
        return styles
    }

    private static func parse(_ text: String) -> Section? {
        var section = Section(), rest = Substring(text), hasDigits = false
        while let character = rest.first {
            if rest.lowercased().hasPrefix("general") {
                guard !hasDigits else { return nil }
                hasDigits = true
                section.elements.append(XMLElement(odfName: "number:number", ["number:min-integer-digits": "1"]))
                rest = rest.dropFirst(7)
                continue
            }
            rest = rest.dropFirst()
            switch character {
            case "\"":
                let words = rest.prefix { $0 != "\"" }
                section.add(String(words))
                rest = rest.dropFirst(words.count + 1)
            case "\\":
                section.add(String(rest.prefix(1)))
                rest = rest.dropFirst()
            case "_":
                section.add(" ")
                rest = rest.dropFirst()
            case "*":
                section.elements.append(.odfText("number:fill-character", [:], String(rest.prefix(1))))
                rest = rest.dropFirst()
            case "[":
                let words = rest.prefix { $0 != "]" }
                rest = rest.dropFirst(words.count + 1)
                guard read(bracket: words, into: &section) else { return nil }
            case "0", "#", "?", ".":
                guard !hasDigits else { return nil }
                hasDigits = true
                if let (fraction, length) = openFraction(String(character) + rest) {
                    section.elements.append(fraction)
                    rest = rest.dropFirst(length - 1)
                    continue
                }
                let run = String(character) + rest.prefix { "0#?,.".contains($0) }
                rest = rest.dropFirst(run.count - 1)
                guard let number = number(run, exponent: &rest) else { return nil }
                section.elements.append(number)
            case "%":
                section.kind = "percentage"
                section.add("%")
            case "@":
                section.kind = "text"
                section.elements.append(XMLElement(odfName: "number:text-content", [:]))
            default:
                if "dmyhsabegDMYHSABEG/".contains(character) { return nil }
                section.add(String(character))
            }
        }
        if section.elements.isEmpty { section.add("") }
        return section
    }

    @discardableResult
    static func read(bracket: Substring, into section: inout Section) -> Bool {
        if bracket.first == "$" {
            let parts = bracket.dropFirst().split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
            guard let sign = parts.first, !sign.isEmpty else { return true }
            let id = parts.count > 1 ? Int64(parts[1], radix: 16).map { Int($0 & 0xFFFF) } : nil
            let locale = locales.first { $0.id == id }
            section.kind = "currency"
            section.elements.append(.odfText(
                "number:currency-symbol", locale.map { ["number:language": $0.language, "number:country": $0.country] } ?? [:], String(sign)
            ))
            return true
        }
        if let color = colors.first(where: { $0.key.lowercased() == bracket.lowercased() }) {
            section.elements.insert(XMLElement(odfName: "style:text-properties", ["fo:color": color.value]), at: 0)
            return true
        }
        if isCondition(String(bracket)) {
            section.condition = bracket.replacingOccurrences(of: "<>", with: "!=")
            return true
        }
        return bracket.lowercased().hasPrefix("color")
    }

    private static func number(_ run: String, exponent rest: inout Substring) -> XMLElement? {
        let halves = run.split(separator: ".", omittingEmptySubsequences: false)
        guard halves.count <= 2 else { return nil }
        let thousands = run.reversed().prefix { $0 == "," }.count
        let whole = halves.count == 1 ? halves[0].dropLast(thousands) : halves[0]
        let decimals = halves.count == 1 ? 0 : halves[1].filter { $0 != "," }.count
        let fixed = halves.count == 1 ? 0 : halves[1].filter { $0 == "0" }.count
        var attributes = [
            "number:decimal-places": String(decimals), "number:min-integer-digits": String(whole.filter { $0 == "0" }.count)
        ]
        if fixed < decimals { attributes["number:min-decimal-places"] = String(fixed) }
        if whole.contains(",") { attributes["number:grouping"] = "true" }
        guard rest.first?.lowercased() == "e", rest.dropFirst().first.map({ "+-".contains($0) }) == true else {
            if (1...4).contains(thousands) { attributes["number:display-factor"] = "1" + String(repeating: "000", count: thousands) }
            return XMLElement(odfName: "number:number", attributes)
        }
        let zeros = rest.dropFirst(2).prefix { $0 == "0" }.count
        rest = rest.dropFirst(2 + zeros)
        attributes["number:min-exponent-digits"] = String(zeros)
        return XMLElement(odfName: "number:scientific-number", attributes)
    }
}
