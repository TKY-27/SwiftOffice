import SwiftOfficeCore

/// Word 16.112 refuses a document with a bookmark around content inside a control for plain text, a date, a list or a
/// checkbox, and one with a picture control that has no picture. An empty bookmark may stand in all of them, and controls
/// of other kinds may hold any. Measured, except for bookmarks in picture controls.
enum WordControlRepair {
    private static let kinds: Set<String> = ["text", "date", "dropDownList", "comboBox", "picture", "checkbox"]

    /// Puts such bookmarks around the control, and makes a picture control without a picture one for any content.
    static func repair(in elements: inout [SwiftOfficeCore.XMLElement]) {
        guard elements.contains(where: { needsRepair($0, isInside: false) }) else { return }
        elements = elements.flatMap { needsRepair($0, isInside: false) ? repaired($0) : [$0] }
    }

    private static func isLimited(_ element: SwiftOfficeCore.XMLElement) -> Bool {
        guard element.localName == "sdt", let properties = element.firstChild(localName: "sdtPr") else { return false }
        return properties.elementChildren.contains { kinds.contains($0.localName) }
    }

    private static func lacksPicture(_ element: SwiftOfficeCore.XMLElement) -> Bool {
        guard element.localName == "sdt",
              element.firstChild(localName: "sdtPr")?.firstChild(localName: "picture") != nil else { return false }
        let content = element.firstChild(localName: "sdtContent")
        return !["drawing", "pict", "object"].contains { content?.firstDescendant(localName: $0) != nil }
    }

    private static func needsRepair(_ element: SwiftOfficeCore.XMLElement, isInside: Bool) -> Bool {
        if isInside, element.localName.hasPrefix("bookmark") { return true }
        if lacksPicture(element) { return true }
        let isInside = isInside || isLimited(element)
        for case .element(let child) in element.children where needsRepair(child, isInside: isInside) { return true }
        return false
    }

    private static func repaired(_ element: SwiftOfficeCore.XMLElement) -> [SwiftOfficeCore.XMLElement] {
        var control = element
        control.children = element.children.flatMap { child -> [SwiftOfficeCore.XMLChild] in
            guard case .element(let inner) = child else { return [child] }
            return repaired(inner).map { .element($0) }
        }
        if lacksPicture(control) {
            for case (let index, .element(var properties)) in control.children.enumerated() where properties.localName == "sdtPr" {
                properties.children.removeAll { if case .element(let child) = $0 { child.localName == "picture" } else { false } }
                control.children[index] = .element(properties)
            }
        }
        guard isLimited(control), let index = control.children.firstIndex(where: {
            if case .element(let child) = $0 { child.localName == "sdtContent" } else { false }
        }), case .element(var content) = control.children[index] else { return [control] }
        var (starts, ends): ([SwiftOfficeCore.XMLElement], [SwiftOfficeCore.XMLElement]) = ([], [])
        content.children = takeBookmarks(from: content.children, &starts, &ends)
        guard !starts.isEmpty || !ends.isEmpty else { return [control] }
        // Around the text of a single paragraph, the bookmark stays in this paragraph.
        let blocks = content.elementChildren
        guard blocks.count == 1, var paragraph = blocks.first, paragraph.localName == "p" else {
            control.children[index] = .element(content)
            return starts + [control] + ends
        }
        let children = paragraph.elementChildren
        content.children = children.filter { $0.localName != "pPr" }.map { .element($0) }
        control.children[index] = .element(content)
        paragraph.children = (children.filter { $0.localName == "pPr" } + starts + [control] + ends).map { .element($0) }
        return [paragraph]
    }

    private static func takeBookmarks(
        from children: [SwiftOfficeCore.XMLChild],
        _ starts: inout [SwiftOfficeCore.XMLElement],
        _ ends: inout [SwiftOfficeCore.XMLElement]
    ) -> [SwiftOfficeCore.XMLChild] {
        var kept: [SwiftOfficeCore.XMLChild] = []
        var index = 0
        while index < children.count {
            let child = children[index]
            index += 1
            guard case .element(var element) = child else {
                kept.append(child)
                continue
            }
            if element.localName == "bookmarkEnd" {
                ends.append(element)
            } else if element.localName == "bookmarkStart" {
                if index < children.count, case .element(let next) = children[index], next.localName == "bookmarkEnd",
                   next.attribute(localName: "id") == element.attribute(localName: "id") {
                    kept += [child, children[index]]
                    index += 1
                } else {
                    starts.append(element)
                }
            } else {
                // The bookmarks of a text box stay in it.
                if element.localName != "txbxContent" { element.children = takeBookmarks(from: element.children, &starts, &ends) }
                kept.append(.element(element))
            }
        }
        return kept
    }
}
