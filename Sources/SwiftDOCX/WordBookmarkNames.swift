import SwiftOfficeCore

/// Word allows 40 characters in the name of a bookmark, OpenDocument and HTML any number. A longer name gets one
/// short name for the whole document, which no other bookmark has, and every reference uses it.
struct WordBookmarkNames {
    private var short: [String: String] = [:]

    static func isLong(_ name: String) -> Bool { name.utf16.count > 40 }

    init(_ names: Set<String> = [], keeping kept: Set<String> = []) {
        // Word does not tell capital letters from small ones here.
        var taken = Set(names.union(kept).map { $0.lowercased() })
        var numbers: [String: Int] = [:]
        for name in names.filter(Self.isLong).subtracting(kept).sorted() {
            let start = Self.prefix(of: name, 40)
            var candidate = start
            while !taken.insert(candidate.lowercased()).inserted {
                let number = numbers[start.lowercased(), default: 1] + 1
                numbers[start.lowercased()] = number
                let suffix = "_\(number)"
                candidate = Self.prefix(of: name, 40 - suffix.utf16.count) + suffix
            }
            short[name] = candidate
        }
    }

    private static func prefix(of name: String, _ limit: Int) -> String {
        var (result, count) = ("", 0)
        for character in name {
            count += character.utf16.count
            guard count <= limit else { break }
            result.append(character)
        }
        return result
    }

    func replace(in elements: inout [SwiftOfficeCore.XMLElement]) {
        guard !short.isEmpty else { return }
        for index in elements.indices { replace(in: &elements[index]) }
    }

    private func replace(in element: inout SwiftOfficeCore.XMLElement) {
        switch element.localName {
        case "bookmarkStart":
            rewrite("name", of: &element) { short[$0] ?? $0 }
        // With an address, the anchor belongs to another file.
        case "hyperlink" where element.attribute(localName: "id") == nil:
            rewrite("anchor", of: &element) { short[$0] ?? $0 }
        case "fldSimple":
            rewrite("instr", of: &element, instruction)
        case "instrText", "delInstrText":
            for index in element.children.indices {
                if case .text(let text) = element.children[index] { element.children[index] = .text(instruction(text)) }
            }
        default:
            break
        }
        for index in element.children.indices {
            guard case .element(var child) = element.children[index] else { continue }
            replace(in: &child)
            element.children[index] = .element(child)
        }
    }

    private func rewrite(_ name: String, of element: inout SwiftOfficeCore.XMLElement, _ change: (String) -> String) {
        for index in element.attributes.indices where element.attributes[index].localName == name {
            element.attributes[index].value = change(element.attributes[index].value)
        }
    }

    /// Replaces names in a field instruction such as `REF name \h` or `HYPERLINK \l "name"`.
    private func instruction(_ text: String) -> String {
        var result = "", word = "", isQuoted = false
        func flush() {
            result += short[word] ?? word
            word = ""
        }
        for character in text {
            if character == "\"" || !isQuoted && character.isWhitespace {
                flush()
                result.append(character)
                if character == "\"" { isQuoted.toggle() }
            } else {
                word.append(character)
            }
        }
        flush()
        return result
    }
}
