import Foundation
import SwiftOfficeCore

/// Preserves Word-only markup when all changes are plain text substitutions.
/// Simultaneous single-pass matching via `TemplateReplacementPlan` prevents cascading replacements.
struct WordSubstitution: Sendable {
    let replacements: [String: String]
    let plan: TemplateReplacementPlan
    let count: Int
    private let sortedUTF8Entries: [(key: [UInt8], value: [UInt8])]

    init(replacements: [String: String], count: Int) {
        let filtered = replacements.filter { !$0.key.isEmpty }
        self.replacements = filtered
        self.plan = TemplateReplacementPlan(filtered)
        self.count = count
        self.sortedUTF8Entries = filtered
            .sorted { lhs, rhs in
                if lhs.key.utf8.count != rhs.key.utf8.count {
                    return lhs.key.utf8.count > rhs.key.utf8.count
                }
                return lhs.key < rhs.key
            }
            .map { (Array($0.key.utf8), Array($0.value.utf8)) }
    }

    init(target: String, replacement: String, count: Int) {
        self.init(replacements: [target: replacement], count: count)
    }

    var containsControlBreakCharacters: Bool {
        replacements.values.contains { value in
            value.contains { $0.isNewline || $0 == "\t" }
        }
    }

    /// Keeps original node boundaries, including empty runs, so bookmarks,
    /// fields, and revision markers remain at their original positions.
    func apply(to root: inout SwiftOfficeCore.XMLElement) -> Int {
        guard !plan.isEmpty else { return 0 }
        var matchCount = 0
        var text: [String] = []
        var result: [String] = []

        func flush() {
            guard !text.isEmpty else { return }
            result += replace(text, count: &matchCount)
            text.removeAll(keepingCapacity: true)
        }

        func collect(_ element: SwiftOfficeCore.XMLElement) {
            switch element.localName {
            case "t":
                text.append(element.textContent)
            case "p", "ins", "fldSimple", "ruby", "rt", "rubyBase", "oMath", "oMathPara", "txbxContent":
                flush()
                element.elementChildren.forEach(collect)
                flush()
            case "tab", "ptab", "cr", "br", "drawing", "noBreakHyphen", "fldChar",
                 "footnoteReference", "endnoteReference", "commentReference":
                flush()
            case "del", "moveFrom", "pPr", "rPr", "object", "instrText", "delText",
                 "oMathParaPr", "ctrlPr", "argPr", "fPr", "sSupPr", "sSubPr", "sSubSupPr",
                 "radPr", "naryPr", "dPr", "mPr", "eqArrPr", "funcPr", "accPr", "barPr":
                break
            default:
                element.elementChildren.forEach(collect)
            }
        }

        collect(root)
        flush()
        guard matchCount > 0 else { return 0 }

        var index = 0
        func update(_ element: inout SwiftOfficeCore.XMLElement) {
            switch element.localName {
            case "t":
                let value = result[index]
                index += 1
                if value != element.textContent {
                    element.children = value.isEmpty ? [] : [.text(value)]
                    element[attribute: "xml:space"] = "preserve"
                }
            case "del", "moveFrom", "pPr", "rPr", "object", "drawing",
                 "tab", "ptab", "cr", "br", "noBreakHyphen", "instrText", "delText",
                 "fldChar", "footnoteReference", "endnoteReference", "commentReference",
                 "oMathParaPr", "ctrlPr", "argPr", "fPr", "sSupPr", "sSubPr", "sSubSupPr",
                 "radPr", "naryPr", "dPr", "mPr", "eqArrPr", "funcPr", "accPr", "barPr":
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
        return matchCount
    }

    func replace(_ strings: [String], count: inout Int) -> [String] {
        guard !strings.isEmpty, !plan.isEmpty else { return strings }
        if strings.count == 1 {
            let (updated, c) = plan.apply(to: strings[0])
            count += c
            return [updated]
        }

        let combined = strings.joined()
        guard !combined.isEmpty else { return strings }
        let (_, probeCount) = plan.apply(to: combined)
        guard probeCount > 0 else { return strings }

        var combinedBytes: [UInt8] = []
        var owner: [Int] = []
        combinedBytes.reserveCapacity(combined.utf8.count)
        owner.reserveCapacity(combined.utf8.count)

        for (runIndex, runText) in strings.enumerated() {
            let utf8Count = runText.utf8.count
            combinedBytes.append(contentsOf: runText.utf8)
            owner.append(contentsOf: repeatElement(runIndex, count: utf8Count))
        }

        var output = Array(repeating: [UInt8](), count: strings.count)
        var cursor = 0
        let total = combinedBytes.count

        while cursor < total {
            var matchedEntry: (key: [UInt8], value: [UInt8])?
            for entry in sortedUTF8Entries {
                let keyLen = entry.key.count
                if cursor + keyLen <= total,
                   combinedBytes[cursor..<(cursor + keyLen)].elementsEqual(entry.key) {
                    matchedEntry = entry
                    break
                }
            }
            if let matchedEntry {
                output[owner[cursor]].append(contentsOf: matchedEntry.value)
                cursor += matchedEntry.key.count
                count += 1
            } else {
                output[owner[cursor]].append(combinedBytes[cursor])
                cursor += 1
            }
        }

        return output.map { String(decoding: $0, as: UTF8.self) }
    }
}

extension WordDocument {
    func isUnmodifiedSinceImport() -> Bool {
        guard let imported = importedSnapshot?.snapshot else { return false }
        return WordContentSnapshot(from: self) == imported
    }

    func patchedSource(limits: SecurityLimits) throws(OfficeError) -> Data? {
        guard let sourcePackage,
              !substitutions.isEmpty,
              let expected = expectedPostSubstitutionSnapshot?.snapshot,
              WordContentSnapshot(from: self) == expected else {
            return nil
        }
        if substitutions.contains(where: \.containsControlBreakCharacters) {
            return nil
        }

        var package = try OPCPackage(data: sourcePackage, limits: limits)
        let mainPath = try WordReader.mainDocumentPath(
            in: package,
            allowMacroAndTemplateVariants: true
        )
        var xmlPaths = [mainPath]
        var xmlPathSet: Set<String> = [mainPath]
        for rel in package.relationships(for: mainPath) where !rel.isExternal {
            if rel.type.hasSuffix("/header") || rel.type.hasSuffix("/footer")
                || rel.type.hasSuffix("/footnotes") || rel.type.hasSuffix("/endnotes")
                || rel.type.hasSuffix("/comments") {
                let target = OPCPackage.resolveTarget(rel.target, relativeTo: mainPath)
                if xmlPathSet.insert(target).inserted {
                    xmlPaths.append(target)
                }
            }
        }

        for edit in substitutions {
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
        return try package.serialize(limits: limits)
    }
}
