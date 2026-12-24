import SwiftOfficeCore

/// A number as a chart shows it for a category.
enum ChartLabel {
    static func text(_ number: Double, format: String, uses1904DateSystem: Bool) -> String {
        let code = String(format.split(separator: ";", omittingEmptySubsequences: false).first ?? "")
        let tokens = tokens(in: code)
        if tokens.contains(where: \.isTime) {
            let serial = number + (uses1904DateSystem ? 1_462 : 0)
            // Excel has dates until the year 9999. A file can hold any number.
            guard (0..<2_958_466).contains(serial) else { return DrawingMLChartWriter.formatNumericValue(number) }
            return date(serial, elapsed: number, tokens)
        }
        guard !code.isEmpty, code.lowercased() != "general" else { return DrawingMLChartWriter.formatNumericValue(number) }
        return VisualElements.formatNumber(number, format: code)
    }

    private enum Token {
        /// `yyyy` is four times `y`.
        case field(Character, Int)
        /// `[h]`, `[m]` or `[s]`: all hours, minutes or seconds, also more than a day has.
        case elapsed(Character, Int)
        /// The digits behind the seconds, as in `ss.000`.
        case fraction(Int)
        case literal(String)
        case halfOfDay(short: Bool)

        var isTime: Bool {
            switch self {
            case .field, .elapsed: true
            default: false
            }
        }
    }

    /// Parts of a date format. No field means that it is none.
    private static func tokens(in code: String) -> [Token] {
        var result: [Token] = []
        var rest = code[...]
        while let next = rest.first {
            let lower = Character(next.lowercased())
            if rest.lowercased().hasPrefix("am/pm") || rest.lowercased().hasPrefix("a/p") {
                let isShort = !rest.lowercased().hasPrefix("am/pm")
                result.append(.halfOfDay(short: isShort))
                rest = rest.dropFirst(isShort ? 3 : 5)
            } else if "ymdhs".contains(lower) {
                let length = rest.prefix { $0.lowercased() == next.lowercased() }.count
                result.append(.field(lower, length))
                rest = rest.dropFirst(length)
            } else if next == "\"" {
                let text = rest.dropFirst().prefix { $0 != "\"" }
                result.append(.literal(String(text)))
                rest = rest.dropFirst(text.count + 2)
            } else if next == "[" {
                // Otherwise a language such as [$-409], or a colour.
                let content = rest.dropFirst().prefix { $0 != "]" }.lowercased()
                if let unit = content.first, "hms".contains(unit), content.allSatisfy({ $0 == unit }) {
                    result.append(.elapsed(unit, content.count))
                }
                rest = rest.drop { $0 != "]" }.dropFirst()
            } else if next == ".", endsWithSeconds(result), rest.dropFirst().first == "0" {
                let digits = rest.dropFirst().prefix { $0 == "0" }.count
                result.append(.fraction(digits))
                rest = rest.dropFirst(digits + 1)
            } else if next == "\\" {
                result.append(.literal(String(rest.dropFirst().prefix(1))))
                rest = rest.dropFirst(2)
            } else if next == "_" || next == "*" {
                rest = rest.dropFirst(2)
            } else {
                result.append(.literal(String(next)))
                rest = rest.dropFirst()
            }
        }
        return result
    }

    private static func endsWithSeconds(_ tokens: [Token]) -> Bool {
        switch tokens.last {
        case .field("s", _), .elapsed("s", _): true
        default: false
        }
    }

    private static func date(_ serial: Double, elapsed number: Double, _ tokens: [Token]) -> String {
        // Excel shows at most three digits behind the seconds, and rounds at the last one that it shows.
        let digits = tokens.reduce(0) { if case .fraction(let count) = $1 { max($0, min(3, count)) } else { $0 } }
        let scale: Int64 = [1, 10, 100, 1_000][digits]
        func ticks(_ days: Double) -> Int64 { Int64((days * 86_400 * Double(scale)).rounded()) }
        let all = ticks(serial), day = Int(all / (86_400 * scale)), time = Int(all / scale % 86_400), rest = Int(all % scale)
        let total = ticks(max(0, number)) / scale
        // Excel counts 29 February 1900, which there was not, and calls the day before the first one 0 January.
        let civil = OPCPackage.civilFromDays(Int64(day - 25_569 + (day < 60 ? 1 : 0)))
        let date = day == 60 ? (year: 1900, month: 2, day: 29) : day == 0 ? (year: 1900, month: 1, day: 0) : civil
        let hour = time / 3_600, minute = time / 60 % 60
        let months = ["January", "February", "March", "April", "May", "June", "July", "August", "September", "October",
                      "November", "December"]
        let weekdays = ["Saturday", "Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday"]
        let hasHalves = tokens.contains { if case .halfOfDay = $0 { true } else { false } }
        func padded(_ value: Int, _ length: Int) -> String { (length > 1 && value < 10 ? "0" : "") + String(value) }
        func named(_ name: String, _ length: Int) -> String {
            String(length == 5 ? name.prefix(1) : length == 3 ? name.prefix(3) : name[...])
        }
        let fields = tokens.map { token -> Character? in
            switch token {
            case .field(let field, _), .elapsed(let field, _): field
            default: nil
            }
        }
        return tokens.enumerated().map { index, token in
            switch token {
            case .literal(let text): return text
            case .elapsed(let unit, let length):
                let count = String(total / (unit == "h" ? 3_600 : unit == "m" ? 60 : 1))
                return String(repeating: "0", count: max(0, length - count.count)) + count
            case .fraction(let count):
                // Another part of the format can show more digits, and `rest` has as many as the longest one.
                let text = String(repeating: "0", count: max(0, digits - String(rest).count)) + String(rest)
                return "." + text.prefix(count) + String(repeating: "0", count: max(0, count - digits))
            case .halfOfDay(let short): return String((hour < 12 ? "AM" : "PM").prefix(short ? 1 : 2))
            case .field("y", let length): return length > 2 ? String(date.year) : padded(date.year % 100, 2)
            case .field("d", let length):
                return length < 3 ? padded(date.day, length) : named(weekdays[day % 7], length)
            case .field("h", let length): return padded(hasHalves ? (hour + 11) % 12 + 1 : hour, length)
            case .field("s", let length): return padded(time % 60, length)
            case .field(_, let length):
                // `m` is minutes behind hours and before seconds.
                let before = fields[..<index].last { $0 != nil } ?? nil, after = fields[(index + 1)...].first { $0 != nil } ?? nil
                if before == "h" || after == "s" { return padded(minute, length) }
                return length < 3 ? padded(date.month, length) : named(months[date.month - 1], length)
            }
        }.joined()
    }
}
