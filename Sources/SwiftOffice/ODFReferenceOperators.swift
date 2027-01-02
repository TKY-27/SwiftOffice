import SwiftXLSX

/// Operators between references: a space in Excel is `!` in OpenFormula (6.4.10), and a comma in parentheses is `~` (6.4.12).
extension OpenFormulaConverter {
    /// Whether the spaces between two places of an Excel formula stand between two references.
    static func isIntersection(_ chars: [Character], from start: Int, to end: Int) -> Bool {
        guard start > 0, end < chars.count else { return false }
        func isInWord(_ character: Character) -> Bool { character.isLetter || character.isNumber || "_.\\$:".contains(character) }
        func isReference(_ word: ArraySlice<Character>) -> Bool {
            guard let first = word.first else { return false }
            // `1:2` is a reference to rows, and `1` a number.
            return first.isLetter || "_\\$".contains(first) || first.isNumber && word.contains(":")
        }
        let next = chars[end...].prefix(while: isInWord)
        guard "('".contains(chars[end]) || isReference(next) else { return false }
        if ")#".contains(chars[start - 1]) { return true }
        let first = chars[..<start].lastIndex { !isInWord($0) }.map { $0 + 1 } ?? 0
        return isReference(chars[first..<start])
    }

    /// Writes the intersection at `index` for Excel, and returns where the formula goes on.
    static func writeIntersection(_ chars: [Character], at index: Int, to output: inout String) -> Int? {
        // `!!` stands between labels, which `resolveLabels` replaces.
        guard index > 0, chars[index - 1] != "!", chars.dropFirst(index + 1).first != "!" else { return nil }
        while output.last == " " { output.removeLast() }
        output.append(" ")
        return chars[(index + 1)...].firstIndex { $0 != " " } ?? chars.count
    }

    /// An error such as `#REF!`, whose last character is not an operator.
    static func errorName(_ chars: [Character], at start: Int) -> String? {
        let errors: [ExcelError] = [.null, .div0, .value, .ref, .name, .num, .na]
        return errors.map(\.rawValue).first { name in
            chars.count - start >= name.count && String(chars[start..<(start + name.count)]).uppercased() == name
        }
    }
}
