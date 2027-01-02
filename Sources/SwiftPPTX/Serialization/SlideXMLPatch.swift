import SwiftOfficeCore
import SwiftOfficeRender

extension SwiftOfficeCore.XMLElement {
    /// Applies the difference between two writer projections to the source element. Neither projection includes
    /// everything the source has, so source content that no projection mentions stays where it is.
    mutating func applyChanges(from old: Self, to new: Self) {
        guard old != new else { return }
        if old.name != new.name { self = new; return }
        if localName == "blip", old[attribute: "r:embed"] != new[attribute: "r:embed"] { removeOtherVersions() }
        for attr in old.attributes where new[attribute: attr.name] == nil {
            self[attribute: attr.name] = nil
        }
        for attr in new.attributes where !old[attribute: attr.name].isExactly(attr.value) {
            self[attribute: attr.name] = attr.value
        }
        let before = old.elementChildren, after = new.elementChildren
        if before.isEmpty && after.isEmpty {
            if old.children != new.children { children = new.children }
            return
        }

        let (sources, replaced) = sourceIndices(of: before)
        let matches = Self.align(before, after)
        var modeled = Set(sources.compactMap { $0 }).union(replaced)
        let matched = Set(matches.compactMap { $0 })
        for (index, node) in before.enumerated() where !matched.contains(index) {
            // Removing every modeled text property must not remove the unmodeled ones.
            guard ["pPr", "rPr"].contains(node.localName), let source = sources[index],
                  case .element(var kept) = children[source] else { continue }
            kept.applyChanges(from: node, to: Self(node.name))
            children[source] = .element(kept)
            modeled.remove(source)
        }

        var output: [XMLChild] = []
        var next = 0
        /// Copies unmodeled source children up to `end`, stopping before one that must follow `node`.
        func copyUnmodeled(until end: Int, before node: Self? = nil) {
            while next < end {
                if !modeled.contains(next) {
                    if let node, case .element(let child) = children[next], !Self.precedes(child, node) { return }
                    output.append(children[next])
                }
                next += 1
            }
        }
        // For each new child, where the next one with a source is.
        var following = [Int](repeating: children.count, count: after.count + 1)
        for position in after.indices.reversed() {
            following[position] = matches[position].flatMap { sources[$0] } ?? following[position + 1]
        }
        for (position, node) in after.enumerated() {
            if let match = matches[position], let source = sources[match], case .element(var kept) = children[source] {
                copyUnmodeled(until: source)
                kept.applyChanges(from: before[match], to: node)
                output.append(.element(kept))
                next = max(next, source + 1)
            } else if let match = matches[position], before[match] == node, !Self.textContent.contains(node.localName) {
                // A default the writer adds to both projections and the source never had.
                continue
            } else {
                copyUnmodeled(until: following[position + 1], before: node)
                // The source can have the element with content that no projection mentions. There is room for one only.
                let isSingle = Self.propertyOrder[node.localName] != nil || ["pPr", "rPr", "endParaRPr"].contains(node.localName)
                func isSame(_ child: XMLChild) -> Bool {
                    if case .element(let element) = child { element.localName == node.localName } else { false }
                }
                if isSingle, let index = output.firstIndex(where: isSame), case .element(var kept) = output[index] {
                    kept.applyChanges(from: Self(node.name), to: node)
                    output[index] = .element(kept)
                } else if isSingle, let index = (next..<children.count).first(where: { !modeled.contains($0) && isSame(children[$0]) }),
                          case .element(var kept) = children[index] {
                    kept.applyChanges(from: Self(node.name), to: node)
                    output.append(.element(kept))
                    modeled.insert(index)
                } else {
                    output.append(.element(node))
                }
            }
        }
        copyUnmodeled(until: children.count)
        children = output
    }

    /// Drops the SVG version of a picture, which PowerPoint prefers, and the original of an artistic effect.
    private mutating func removeOtherVersions() {
        mapElements { list in
            guard list.localName == "extLst" else { return }
            list.children.removeAll { child in
                guard case .element(let node) = child else { return false }
                return node.firstChild(localName: "svgBlip") != nil || node.firstChild(localName: "imgProps") != nil
            }
        }
        if let index = childIndex("extLst"), case .element(let list) = children[index], list.elementChildren.isEmpty {
            children.remove(at: index)
        }
    }

    private static let textContent: Set<String> = ["p", "r", "br", "fld"]

    /// Source position of each projected child, pairing the nth child of a name with the nth of that name.
    ///
    /// Text content that differs in number cannot be paired safely, for example when the source writes a line break
    /// as a newline in a run. All of it is then regenerated, and `replaced` holds the source positions to drop.
    private func sourceIndices(of projection: [Self]) -> (sources: [Int?], replaced: [Int]) {
        var positions: [String: [Int]] = [:]
        for (index, child) in children.enumerated() {
            if case .element(let node) = child { positions[node.localName, default: []].append(index) }
        }
        let counts = Dictionary(grouping: projection, by: \.localName).mapValues(\.count)
        let regenerated = Self.textContent.contains { positions[$0, default: []].count != counts[$0, default: 0] }
        var used: [String: Int] = [:]
        let sources = projection.map { node -> Int? in
            let name = node.localName
            let index = used[name, default: 0]
            used[name] = index + 1
            let found = positions[name] ?? []
            if regenerated, Self.textContent.contains(name) { return nil }
            return found.indices.contains(index) ? found[index] : nil
        }
        return (sources, regenerated ? Self.textContent.flatMap { positions[$0] ?? [] } : [])
    }

    /// For each new child, the old child it continues. Equal children at both ends pair up first; the rest pair by
    /// name in order, so an insertion or removal in the middle does not shift its neighbours.
    private static func align(_ old: [Self], _ new: [Self]) -> [Int?] {
        var matches = [Int?](repeating: nil, count: new.count)
        var start = 0
        while start < min(old.count, new.count), old[start] == new[start] {
            matches[start] = start
            start += 1
        }
        var end = 0
        while end < min(old.count, new.count) - start, old[old.count - 1 - end] == new[new.count - 1 - end] {
            end += 1
            matches[new.count - end] = old.count - end
        }
        // Positions still to use for each name, last one first.
        var candidates: [String: [Int]] = [:]
        for index in (start..<(old.count - end)).reversed() { candidates[old[index].localName, default: []].append(index) }
        var cursor = start
        for position in start..<(new.count - end) {
            let name = new[position].localName
            while let match = candidates[name]?.popLast() {
                guard match >= cursor else { continue }
                matches[position] = match
                cursor = match + 1
                break
            }
        }
        return matches
    }

    /// Schema order of the DrawingML properties that can be added next to unmodeled ones.
    private static let propertyOrder: [String: Int] = {
        let names = [
            "bodyPr", "lstStyle", "xfrm", "custGeom", "prstGeom", "lnSpc", "spcBef", "spcAft", "buClrTx", "buClr", "buSzTx",
            "buSzPct", "buSzPts", "buFontTx", "buFont", "buNone", "buAutoNum", "buChar", "buBlip", "tabLst", "defRPr",
            "noFill", "solidFill", "gradFill", "blipFill", "pattFill", "grpFill", "ln", "prstDash", "custDash", "round",
            "bevel", "miter", "headEnd", "tailEnd", "effectLst", "effectDag", "highlight", "latin", "ea", "cs", "sym",
            "hlinkClick", "hlinkMouseOver", "scene3d", "sp3d", "extLst"
        ]
        return Dictionary(uniqueKeysWithValues: names.enumerated().map { ($1, $0) })
    }()

    private static func precedes(_ child: Self, _ node: Self) -> Bool {
        guard let rank = propertyOrder[node.localName] else { return child.localName != "extLst" }
        return propertyOrder[child.localName].map { $0 < rank } ?? true
    }

    var relationshipIDs: Set<String> {
        var ids = Set<String>()
        func collect(_ node: Self) {
            for attr in node.attributes where node.isRelationshipAttribute(attr) && !attr.value.isEmpty {
                ids.insert(attr.value)
            }
            for case .element(let child) in node.children { collect(child) }
        }
        collect(self)
        return ids
    }
}

extension TextBody {
    /// The body with new text and as much of its paragraph and run formatting as the text allows.
    func replacingText(with text: String) -> TextBody {
        func lines(_ text: String) -> [String] { text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init) }
        var remaining = lines(text)[...]
        let heights = paragraphs.map { lines($0.plainText).count }
        var result = self
        if remaining.count == heights.reduce(0, +) {
            // Same number of lines: a line break inside a paragraph stays a line break.
            result.paragraphs = zip(paragraphs, heights).map { paragraph, height in
                defer { remaining = remaining.dropFirst(height) }
                return paragraph.replacingText(with: remaining.prefix(height).joined(separator: "\n"))
            }
        } else {
            result.paragraphs = remaining.enumerated().map { index, line in
                let template = paragraphs.isEmpty ? TextParagraph(runs: []) : paragraphs[min(index, paragraphs.count - 1)]
                return template.replacingText(with: line)
            }
        }
        return result
    }
}

private extension TextRun {
    var isField: Bool { if case .field = content { true } else { false } }
}

extension TextParagraph {
    /// Replaces only the characters that differ, so runs outside the edit keep their formatting.
    func replacingText(with text: String) -> TextParagraph {
        // Scalars, because a character can begin in one run and end in the next.
        let old = Array(plainText.unicodeScalars), new = Array(text.unicodeScalars)
        func string(_ scalars: ArraySlice<Unicode.Scalar>) -> String {
            var view = String.UnicodeScalarView()
            view.append(contentsOf: scalars)
            return String(view)
        }
        let limit = min(old.count, new.count)
        var prefix = 0, suffix = 0
        while prefix < limit, old[prefix] == new[prefix] { prefix += 1 }
        while suffix < limit - prefix, old[old.count - 1 - suffix] == new[new.count - 1 - suffix] { suffix += 1 }
        let removed = prefix..<(old.count - suffix)
        var insertion = string(new[prefix..<(new.count - suffix)])

        var result = self
        result.runs = []
        var start = 0
        for run in runs {
            let scalars = Array(run.plainText.unicodeScalars)
            let end = start + scalars.count
            let head = scalars.prefix(max(0, removed.lowerBound - start))
            let tail = scalars.suffix(max(0, end - max(start, removed.upperBound)))
            let inserted = removed.lowerBound <= end ? insertion : ""
            if !inserted.isEmpty { insertion = "" }
            start = end
            if head.count + tail.count >= scalars.count, inserted.isEmpty || (run.isField && (head.isEmpty || tail.isEmpty)) {
                if inserted.isEmpty {
                    result.runs.append(run)
                } else {
                    let added = TextRun(inserted, style: run.style, hyperlink: run.hyperlink)
                    result.runs += head.isEmpty ? [added, run] : [run, added]
                }
            } else {
                let updated = string(head) + inserted + string(tail)
                if !updated.isEmpty { result.runs.append(TextRun(updated, style: run.style, hyperlink: run.hyperlink)) }
            }
        }
        if !insertion.isEmpty { result.runs.append(TextRun(insertion, style: runs.last?.style ?? TextStyle())) }
        return result
    }
}
