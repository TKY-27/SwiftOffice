/// Swift takes two strings for equal when they show the same characters: "é" may be one code point, or an "e" with an accent
/// behind it. Files keep the difference, and so must an edit that only changes it. Names of files on a Mac bring it into
/// documents, in Japanese for example.
extension String {
    package func isExactly(_ other: String) -> Bool {
        self == other && utf8.elementsEqual(other.utf8)
    }
}

extension Optional where Wrapped == String {
    package func isExactly(_ other: String?) -> Bool {
        guard let self, let other else { return self == other }
        return self.isExactly(other)
    }
}

extension Array where Element == String {
    package func isExactly(_ other: [String]) -> Bool {
        count == other.count && zip(self, other).allSatisfy { $0.isExactly($1) }
    }
}

extension Dictionary where Key == String, Value == String {
    package func isExactly(_ other: [String: String]) -> Bool {
        self == other && allSatisfy { key, value in
            other.index(forKey: key).map { other[$0].key.isExactly(key) && other[$0].value.isExactly(value) } ?? false
        }
    }
}

/// A key for tables of texts that must not be mixed up.
package struct ExactText: Hashable, Sendable {
    package let text: String

    package init(_ text: String) { self.text = text }

    package static func == (lhs: Self, rhs: Self) -> Bool { lhs.text.isExactly(rhs.text) }
}
