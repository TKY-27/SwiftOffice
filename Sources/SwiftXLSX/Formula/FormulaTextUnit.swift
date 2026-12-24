import Foundation

/// What `LEN`, `MID`, `FIND`, `SEARCH` and `REPLACE` count.
///
/// Excel counts UTF-16 units, so many emoji are two, unless the workbook has compatibility version 2. `LEFT` and `RIGHT`
/// count code points in every version. No function counts what a reader sees as one character: a line break of Windows
/// is always two, and so is a letter with a separate accent.
enum FormulaTextUnit {
    case utf16, codePoint

    func count(_ text: String) -> Int {
        self == .utf16 ? text.utf16.count : text.unicodeScalars.count
    }

    /// Up to `length` units behind the first `start`. A cut through a pair leaves a replacement character.
    func slice(_ text: String, from start: Int, length: Int) -> String {
        let total = count(text)
        let lower = min(max(0, start), total), upper = lower + min(max(0, length), total - lower)
        guard lower < upper else { return "" }
        if lower == 0, upper == total { return text }
        switch self {
        case .utf16:
            let units = text.utf16
            let from = units.index(units.startIndex, offsetBy: lower)
            return String(decoding: units[from..<units.index(from, offsetBy: upper - lower)], as: UTF16.self)
        case .codePoint:
            let scalars = text.unicodeScalars
            let from = scalars.index(scalars.startIndex, offsetBy: lower)
            return String(scalars[from..<scalars.index(from, offsetBy: upper - lower)])
        }
    }

    /// Position of `needle` at or behind `start`, both counted from 1. Upper and lower case differ.
    func position(of needle: String, in text: String, from start: Int) -> Int? {
        switch self {
        case .utf16: Self.position(of: Array(needle.utf16), in: Array(text.utf16), from: start)
        case .codePoint: Self.position(of: Array(needle.unicodeScalars), in: Array(text.unicodeScalars), from: start)
        }
    }

    static func position<Unit: Equatable>(of needle: [Unit], in text: [Unit], from start: Int) -> Int? {
        guard start >= 1, start <= text.count + 1, needle.count <= text.count - (start - 1) else { return nil }
        guard let first = needle.first else { return start }
        for index in (start - 1)...(text.count - needle.count)
            where text[index] == first && text[index..<(index + needle.count)].elementsEqual(needle) {
            return index + 1
        }
        return nil
    }

    /// Code points before the unit at `position`, which counts from 1; `nil` behind the end.
    func codePoints(before position: Int, in text: String) -> Int? {
        guard self == .utf16 else { return position - 1 <= text.unicodeScalars.count ? position - 1 : nil }
        guard position - 1 <= text.utf16.count else { return nil }
        var (units, result) = (0, 0)
        for scalar in text.unicodeScalars where units < position - 1 {
            units += scalar.utf16.count
            result += 1
        }
        return result
    }
}
