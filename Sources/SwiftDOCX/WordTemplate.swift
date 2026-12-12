import Foundation
import SwiftOfficeCore
import struct SwiftOfficeCore.XMLElement

/// Preserve Word-only markup when all changes are plain text substitutions.
/// The ordinary document writer handles structural changes.
struct WordSubstitution: Sendable, Hashable {
    let target: String
    let replacement: String
    let count: Int

    /// Keep the original node boundaries, including empty runs, so bookmarks,
    /// fields and revision markers remain at their original positions.
    func apply(to root: inout XMLElement) -> Int {
        let pattern = Array(target)
        let inserted = Array(replacement)
        var count = 0
        var text: [String] = []
        var result: [String] = []
        func flush() {
            guard !text.isEmpty else { return }
            result += Self.replace(text, pattern: pattern, replacement: inserted, count: &count)
            text.removeAll(keepingCapacity: true)
        }
        func collect(_ element: XMLElement) {
            switch element.localName {
            case "t":
                text.append(element.textContent)
            case "p":
                flush()
                element.elementChildren.forEach(collect)
                flush()
            case "tab", "ptab", "cr", "br", "drawing", "noBreakHyphen": flush()
            case "del", "moveFrom", "pPr", "rPr", "pict", "object": break
            default: element.elementChildren.forEach(collect)
            }
        }
        collect(root)
        flush()
        guard count > 0 else { return 0 }
        var index = 0
        func update(_ element: inout XMLElement) {
            switch element.localName {
            case "t":
                let value = result[index]
                index += 1
                if value != element.textContent {
                    element.children = [.text(value)]
                    element[attribute: "xml:space"] = "preserve"
                }
            case "del", "moveFrom", "pPr", "rPr", "pict", "object", "drawing",
                 "tab", "ptab", "cr", "br", "noBreakHyphen": break
            default:
                for i in element.children.indices {
                    if case .element(var child) = element.children[i] {
                        update(&child)
                        element.children[i] = .element(child)
                    }
                }
            }
        }
        update(&root)
        return count
    }

    static func replace(_ strings: [String], pattern: [Character], replacement: [Character], count: inout Int) -> [String] {
        var characters: [Character] = []
        var owner: [Int] = []
        for (index, text) in strings.enumerated() {
            characters += text
            owner += Array(repeating: index, count: text.count)
        }
        var output = Array(repeating: [Character](), count: strings.count)
        var position = 0
        while position < characters.count {
            if characters[position...].starts(with: pattern) {
                output[owner[position]] += replacement
                position += pattern.count
                count += 1
            } else {
                output[owner[position]].append(characters[position])
                position += 1
            }
        }
        return output.map { String($0) }
    }
}

extension WordDocument {
    func sameContent(as other: Self) -> Bool {
        blocks == other.blocks && pageSetup == other.pageSetup && header == other.header && footer == other.footer
    }

    func patchedSource(_ source: OPCPackage, limits: SecurityLimits) throws(OfficeError) -> Data? {
        guard !substitutions.isEmpty else { return nil }
        var package = source
        let path = try WordReader.mainDocumentPath(in: package)
        guard var xml = try package.xmlPart(path, limits: limits) else { return nil }
        for edit in substitutions {
            guard !edit.replacement.contains(where: { $0.isNewline || $0 == "\t" }),
                  edit.apply(to: &xml.root) == edit.count else { return nil }
        }
        try package.setXMLPart(path, contentType: nil, document: xml)
        // Re-read before committing to the fast path. A caller may also have
        // changed a style, a header, page geometry or an unrelated paragraph.
        let candidate = try WordReader.read(package: package, data: Data(), limits: limits)
        guard sameContent(as: candidate) else { return nil }
        return try package.serialize(limits: limits)
    }
}
