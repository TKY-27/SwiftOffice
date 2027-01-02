import SwiftOfficeCore

struct SharedStringTable {
    private struct PhoneticKey: Hashable {
        let text: ExactText
        let phonetic: ExactText
    }

    private let sourceItems: [SwiftOfficeCore.XMLElement]
    private var items: [SwiftOfficeCore.XMLElement] = []
    private var indexByEscapedText: [ExactText: Int] = [:]
    private var indexByTextAndPhonetic: [PhoneticKey: Int] = [:]
    private var remappedSourceIndices: [Int: Int] = [:]
    /// First index of each distinct `<si>`, replacing `items.firstIndex(of:)` scans for rich/phonetic items.
    private var indexByElement: [SwiftOfficeCore.XMLElement: Int] = [:]
    private(set) var totalReferences: Int = 0

    private let sourceRoot: SwiftOfficeCore.XMLElement?
    private var freeSlots: [Int] = []
    var isEmpty: Bool {
        guard items.isEmpty, let sourceRoot else { return items.isEmpty }
        return sourceRoot.elementChildren.allSatisfy { $0.localName == "sstItem" || $0.localName == "si" }
            && sourceRoot.attributes.allSatisfy { ["xmlns", "count", "uniqueCount"].contains($0.name) }
    }

    init(
        _ existingItems: [SwiftOfficeCore.XMLElement] = [],
        root: SwiftOfficeCore.XMLElement? = nil,
        preservedSheets: [Worksheet] = [],
        preserveSourceOrder: Bool = false
    ) {
        sourceItems = existingItems
        sourceRoot = root
        // Verbatim worksheets cannot be renumbered. Leave no deleted strings in the gaps.
        let references = preservedSheets.lazy.flatMap(\.sourceStringIndices)
        var pinned = Set(references)
        totalReferences = preservedSheets.reduce(0) { $0 + $1.sourceStringIndices.count }
        if preserveSourceOrder { pinned.formUnion(existingItems.indices) }
        guard let last = pinned.max(), existingItems.indices.contains(last) else { return }
        for idx in 0...last {
            guard pinned.contains(idx) else {
                freeSlots.append(idx)
                items.append(SwiftOfficeCore.XMLElement("si", elements: [SwiftOfficeCore.XMLElement("t")]))
                continue
            }
            var si = existingItems[idx]
            si.name = "si"
            items.append(si)
            remappedSourceIndices[idx] = idx
            if si.children.count == 1, case .element(let text) = si.children[0], text.localName == "t" {
                indexByEscapedText[ExactText(text.textContent)] = idx
            } else {
                indexByElement[si] = idx
            }
        }
        freeSlots.reverse()
    }

    /// Single-`<t>` items are found through `indexByEscapedText`, so only structured items are hashed.
    private mutating func appendItem(_ si: SwiftOfficeCore.XMLElement, plainText: Bool = false) -> Int {
        let idx = freeSlots.popLast() ?? items.count
        if idx == items.count { items.append(si) } else { items[idx] = si }
        if !plainText && indexByElement[si] == nil { indexByElement[si] = idx }
        return idx
    }

    mutating func retainExistingReference(at oldIndex: Int) -> Int? {
        guard sourceItems.indices.contains(oldIndex) else { return nil }
        totalReferences += 1
        if let mapped = remappedSourceIndices[oldIndex] {
            return mapped
        }
        var si = sourceItems[oldIndex]
        if si.name != "si" {
            si.name = "si"
        }
        let children = si.elementChildren
        if children.count == 1, children[0].localName == "t" {
            let raw = children[0].textContent
            if let existing = indexByEscapedText[ExactText(raw)], items[existing] == si {
                remappedSourceIndices[oldIndex] = existing
                return existing
            }
            let idx = appendItem(si, plainText: true)
            if indexByEscapedText[ExactText(raw)] == nil {
                indexByEscapedText[ExactText(raw)] = idx
            }
            remappedSourceIndices[oldIndex] = idx
            return idx
        }
        if let existing = indexByElement[si] {
            remappedSourceIndices[oldIndex] = existing
            return existing
        }
        let idx = appendItem(si)
        remappedSourceIndices[oldIndex] = idx
        return idx
    }

    mutating func internRichSI(_ si: SwiftOfficeCore.XMLElement) -> Int {
        totalReferences += 1
        var normalized = si
        normalized.name = "si"
        if let existing = indexByElement[normalized] {
            return existing
        }
        return appendItem(normalized)
    }

    mutating func intern(
        escapedText: String,
        preserveSpace: Bool,
        escapedPhonetic: String? = nil,
        baseUTF16Count: Int = 0
    ) -> Int {
        totalReferences += 1
        if let ph = escapedPhonetic {
            let key = PhoneticKey(text: ExactText(escapedText), phonetic: ExactText(ph))
            if let existing = indexByTextAndPhonetic[key] {
                return existing
            }
            let tAttrs: [(String, String)] = preserveSpace ? [("xml:space", "preserve")] : []
            let phAttrs: [(String, String)] = SpreadsheetXML.needsPreserveSpace(ph)
                ? [("xml:space", "preserve")]
                : []
            let rPhAttrs = [("sb", "0"), ("eb", String(max(0, baseUTF16Count)))]
            let si = SwiftOfficeCore.XMLElement("si", elements: [
                SwiftOfficeCore.XMLElement("t", tAttrs, text: escapedText),
                SwiftOfficeCore.XMLElement("rPh", rPhAttrs, elements: [
                    SwiftOfficeCore.XMLElement("t", phAttrs, text: ph)
                ]),
                SwiftOfficeCore.XMLElement("phoneticPr", [("fontId", "0")])
            ])
            let idx = appendItem(si)
            indexByTextAndPhonetic[key] = idx
            return idx
        }

        if let existing = indexByEscapedText[ExactText(escapedText)] {
            return existing
        }
        let attrs: [(String, String)] = preserveSpace ? [("xml:space", "preserve")] : []
        let si = SwiftOfficeCore.XMLElement("si", elements: [
            SwiftOfficeCore.XMLElement("t", attrs, text: escapedText)
        ])
        let idx = appendItem(si, plainText: true)
        indexByEscapedText[ExactText(escapedText)] = idx
        return idx
    }

    func document() -> SwiftOfficeCore.XMLDocument {
        var root = sourceRoot?.withDefaultNamespace() ?? SwiftOfficeCore.XMLElement("sst")
        if root[attribute: "xmlns"] == nil { root[attribute: "xmlns"] = SpreadsheetXML.namespace }
        root[attribute: "count"] = String(totalReferences)
        root[attribute: "uniqueCount"] = String(items.count)
        root.children.removeAll {
            guard case .element(let child) = $0 else { return false }
            return child.localName == "sstItem" || child.localName == "si"
        }
        root.children.insert(contentsOf: items.map(XMLChild.element), at: 0)
        return SwiftOfficeCore.XMLDocument(root: root)
    }
}
