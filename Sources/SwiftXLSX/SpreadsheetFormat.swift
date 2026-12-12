import Foundation

enum SpreadsheetFormat {
    static let builtIn: [Int: String] = [
        1: "0", 2: "0.00", 3: "#,##0", 4: "#,##0.00", 9: "0%", 10: "0.00%",
        11: "0.00E+00", 12: "# ?/?", 13: "# ??/??", 14: "m/d/yy", 15: "d-mmm-yy",
        16: "d-mmm", 17: "mmm-yy", 18: "h:mm AM/PM", 19: "h:mm:ss AM/PM",
        20: "h:mm", 21: "h:mm:ss", 22: "m/d/yy h:mm", 37: "#,##0;(#,##0)",
        38: "#,##0;[Red](#,##0)", 39: "#,##0.00;(#,##0.00)", 40: "#,##0.00;[Red](#,##0.00)",
        45: "mm:ss", 46: "[h]:mm:ss", 47: "mm:ss.0", 49: "@"
    ]
    static let dateFormat = "yyyy-mm-dd hh:mm:ss"

    static func code(for id: Int) -> String? {
        if (27...36).contains(id) || (50...58).contains(id) { return "yyyy-mm-dd" }
        return builtIn[id]
    }

    static func isDate(_ code: String?) -> Bool {
        guard let code else { return false }
        let cleaned = code.lowercased().replacingOccurrences(
            of: #""[^"]*"|\\.|\[[^\]]*\]"#, with: "", options: .regularExpression
        )
        return cleaned.contains(where: { "ydhms".contains($0) })
    }

    /// Excel pretends that 1900 was a leap year. Serial 60 has no corresponding Gregorian date.
    static func date(_ serial: Double, epoch1904: Bool) -> Date? {
        guard serial.isFinite, abs(serial) < 4_000_000,
              epoch1904 || !(60..<61).contains(serial) else { return nil }
        let offset: Double = epoch1904 ? 24_107 : (serial < 60 ? 25_568 : 25_569)
        return Date(timeIntervalSince1970: (serial - offset) * 86_400)
    }

    static func serial(_ date: Date, epoch1904: Bool) -> Double {
        let days = date.timeIntervalSince1970 / 86_400
        return days + (epoch1904 ? 24_107 : (days < -25_508 ? 25_568 : 25_569))
    }

    static func display(_ cell: Cell) -> String {
        switch cell.value {
        case .blank: return cell.formula.map { "=" + $0 } ?? ""
        case .boolean(let value): return value ? "TRUE" : "FALSE"
        case .text(let text), .error(let text): return text
        case .date(let date):
            let code = cell.style.numberFormat?.lowercased() ?? dateFormat
            let time = code.contains("h") || code.contains("s")
            let day = code.contains("d") || code.contains("y") || !time
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            formatter.dateFormat = day ? (time ? "yyyy-MM-dd HH:mm:ss" : "yyyy-MM-dd") : "HH:mm:ss"
            return formatter.string(from: date)
        case .number(let number):
            guard let code = cell.style.numberFormat?.split(separator: ";").first,
                  code.contains("0"), !isDate(String(code)) else { return general(number) }
            let formatter = NumberFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.numberStyle = .decimal
            formatter.usesGroupingSeparator = code.contains(",")
            let decimals = code.split(separator: ".", maxSplits: 1)
            let places = decimals.count > 1 ? decimals[1].prefix(while: { $0 == "0" || $0 == "#" }) : ""
            formatter.minimumFractionDigits = min(15, places.filter { $0 == "0" }.count)
            formatter.maximumFractionDigits = min(15, places.count)
            let percent = code.contains("%")
            let prefix = code.first(where: { "$€£¥".contains($0) }).map(String.init) ?? ""
            let value = formatter.string(from: NSNumber(value: number * (percent ? 100 : 1))) ?? general(number)
            return prefix + value + (percent ? "%" : "")
        }
    }

    static func general(_ value: Double) -> String {
        let s = String(value)
        return s.hasSuffix(".0") ? String(s.dropLast(2)) : s
    }
}
