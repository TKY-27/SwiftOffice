import Foundation
import SwiftOfficeCore

/// Preserve Word-only markup when all changes are plain text substitutions.
/// The ordinary document writer handles structural changes.
struct WordSubstitution: Sendable, Hashable {
    let target: String
    let replacement: String
    let count: Int

    /// Keep the original node boundaries, including empty runs, so bookmarks,
    /// fields and revision markers remain at their original positions.
    func apply(to root: inout SwiftOfficeCore.XMLElement) -> Int {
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
        func collect(_ element: SwiftOfficeCore.XMLElement) {
            switch element.localName {
            case "t":
                text.append(element.textContent)
            case "p", "ins", "fldSimple", "ruby", "rt", "rubyBase":
                flush()
                element.elementChildren.forEach(collect)
                flush()
            case "tab", "ptab", "cr", "br", "drawing", "noBreakHyphen", "fldChar",
                 "footnoteReference", "endnoteReference", "commentReference":
                flush()
            case "del", "moveFrom", "pPr", "rPr", "pict", "object", "instrText", "delText":
                break
            default:
                element.elementChildren.forEach(collect)
            }
        }
        collect(root)
        flush()
        guard count > 0 else { return 0 }
        var index = 0
        func update(_ element: inout SwiftOfficeCore.XMLElement) {
            switch element.localName {
            case "t":
                let value = result[index]
                index += 1
                if value != element.textContent {
                    element.children = [.text(value)]
                    element[attribute: "xml:space"] = "preserve"
                }
            case "del", "moveFrom", "pPr", "rPr", "pict", "object", "drawing",
                 "tab", "ptab", "cr", "br", "noBreakHyphen", "instrText", "delText",
                 "fldChar", "footnoteReference", "endnoteReference", "commentReference":
                break
            default:
                for idx in element.children.indices {
                    if case .element(var child) = element.children[idx] {
                        update(&child)
                        element.children[idx] = .element(child)
                    }
                }
            }
        }
        update(&root)
        return count
    }

    static func replace(
        _ strings: [String],
        pattern: [Character],
        replacement: [Character],
        count: inout Int
    ) -> [String] {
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
        sections == other.sections
            && evenAndOddHeaders == other.evenAndOddHeaders
            && footnotes == other.footnotes
            && endnotes == other.endnotes
            && comments == other.comments
            && properties == other.properties
    }

    func patchedSource(_ source: OPCPackage, limits: SecurityLimits) throws(OfficeError) -> Data? {
        guard !substitutions.isEmpty else { return nil }
        var package = source
        let mainPath = try WordReader.mainDocumentPath(in: package)
        var xmlPaths = [mainPath]
        for rel in package.relationships(for: mainPath) where !rel.isExternal {
            if rel.type.hasSuffix("/header") || rel.type.hasSuffix("/footer")
                || rel.type.hasSuffix("/footnotes") || rel.type.hasSuffix("/endnotes")
                || rel.type.hasSuffix("/comments") {
                let target = OPCPackage.resolveTarget(rel.target, relativeTo: mainPath)
                if !xmlPaths.contains(target) { xmlPaths.append(target) }
            }
        }
        for edit in substitutions {
            guard !edit.replacement.contains(where: { $0.isNewline || $0 == "\t" }) else { return nil }
            var totalApplied = 0
            for partPath in xmlPaths {
                guard var xml = try package.xmlPart(partPath, limits: limits) else { continue }
                let applied = edit.apply(to: &xml.root)
                if applied > 0 {
                    totalApplied += applied
                    try package.setXMLPart(partPath, contentType: nil, document: xml)
                }
            }
            guard totalApplied == edit.count else { return nil }
        }
        let candidate = try WordReader.read(package: package, data: Data(), limits: limits)
        guard sameContent(as: candidate) else { return nil }
        return try package.serialize(limits: limits)
    }
}
