/// The open parentheses while a formula is translated from left to right.
struct FormulaCalls {
    struct Call {
        /// Nil for parentheses that only group.
        let function: String?
        /// Whether the function has another name or other arguments in the result.
        let isTranslated: Bool
        /// Where the name of the function begins in the output.
        let start: Int
        /// Where the current argument begins in the output, and whether it is a union that is not in parentheses.
        var argument: Int
        var isUnion = false
        /// Places of the separators in the output.
        var separators: [Int] = []
        /// Names that `LET` or `LAMBDA` gives, and one whose value has not ended yet.
        fileprivate var names: [String] = []
        fileprivate var pending: String?

        fileprivate var isLet: Bool { function == "LET" || function == "COM.MICROSOFT.LET" }
        fileprivate var isLambda: Bool { function == "LAMBDA" || function == "COM.MICROSOFT.LAMBDA" }
    }

    private(set) var open: [Call] = []
    /// How many open calls give each name.
    private var names: [String: Int] = [:]

    var isInCall: Bool { open.last?.function != nil }

    /// `function` is in capital letters. `output` ends behind the parenthesis.
    mutating func begin(_ function: String?, isTranslated: Bool = false, start: Int = 0, argument: Int = 0) {
        open.append(Call(function: function, isTranslated: isTranslated, start: start, argument: argument))
    }

    mutating func separate(at place: Int = 0, next argument: Int = 0) {
        guard var call = open.popLast() else { return }
        call.separators.append(place)
        (call.argument, call.isUnion) = (argument, false)
        if call.separators.count.isMultiple(of: 2), let name = call.pending {
            names[name, default: 0] += 1
            call.names.append(name)
            call.pending = nil
        }
        open.append(call)
    }

    mutating func markUnion() {
        if !open.isEmpty { open[open.count - 1].isUnion = true }
    }

    mutating func end() -> Call? {
        guard let call = open.popLast() else { return nil }
        for name in call.names { names[name, default: 1] -= 1 }
        return call
    }

    /// Remembers a word that a separator follows, and returns `true`, if it is a name of `LET` or `LAMBDA`.
    @discardableResult
    mutating func name(_ word: String) -> Bool {
        guard let call = open.last, call.isLet && call.separators.count.isMultiple(of: 2) || call.isLambda else { return false }
        let word = word.uppercased()
        if call.isLet {
            open[open.count - 1].pending = word
        } else {
            names[word, default: 0] += 1
            open[open.count - 1].names.append(word)
        }
        return true
    }

    /// Whether the word is a name of the formula here, and not a function.
    func isName(_ word: String) -> Bool { names[word.uppercased(), default: 0] > 0 }

    /// `true` if the next character that is not a space is one of these.
    static func isNext(_ wanted: Set<Character>, in chars: [Character], from index: Int) -> Bool {
        chars[index...].first { !$0.isWhitespace }.map(wanted.contains) ?? false
    }
}
