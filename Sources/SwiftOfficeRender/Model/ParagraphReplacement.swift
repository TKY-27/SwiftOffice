import SwiftOfficeCore

extension XMLElement {
    /// Changes the words of a text body that differ, in the runs that hold them. All other nodes stay as they are.
    ///
    /// New words look like those that they replace, and a new line becomes a paragraph like the one that it was in. A field
    /// whose words change becomes a run, because an application would write its own text there again.
    package mutating func replaceParagraphs(with text: String) {
        struct Place: Hashable {
            let paragraph: Int
            let child: Int
        }
        let found = children(localName: "p")
        let paragraphs = found.isEmpty ? [Self("a:p")] : found
        var letters: [(scalar: Unicode.Scalar, run: Place?)] = []
        /// Where new words go if no run is next to them: behind the line break or paragraph start before them.
        var gaps: [Place] = [Place(paragraph: 0, child: paragraphs[0].textStart)]
        for (number, paragraph) in paragraphs.enumerated() {
            if number > 0 {
                letters.append(("\n", nil))
                gaps.append(Place(paragraph: number, child: paragraph.textStart))
            }
            for (index, child) in paragraph.children.enumerated() {
                guard case .element(let node) = child else { continue }
                let place = Place(paragraph: number, child: index), isBreak = node.localName == "br"
                let words = isBreak ? "\n" : node.runText
                letters += words.unicodeScalars.map { ($0, isBreak ? nil : place) }
                gaps += words.unicodeScalars.map { _ in Place(paragraph: number, child: isBreak ? index + 1 : index) }
            }
        }

        let new = Array(text.unicodeScalars)
        var removed: Set<Int> = []
        /// By run and by position in the text, and those without a run by what they stand before.
        var added: [Place: [Int: ArraySlice<Unicode.Scalar>]] = [:]
        var loose: [Place: (words: ArraySlice<Unicode.Scalar>, look: Place?)] = [:]
        for change in Self.differences(from: letters.map(\.scalar), to: new) {
            removed.formUnion(change.old)
            guard !change.new.isEmpty else { continue }
            let (start, end) = (change.old.lowerBound, change.old.upperBound)
            if let index = change.old.first(where: { letters[$0].run != nil }), let run = letters[index].run {
                added[run, default: [:]][index] = new[change.new]
            } else if start > 0, let run = letters[start - 1].run {
                added[run, default: [:]][start] = new[change.new]
            } else if end < letters.count, let run = letters[end].run {
                added[run, default: [:]][end] = new[change.new]
            } else {
                let look = letters[..<start].last { $0.run != nil } ?? letters[end...].first { $0.run != nil }
                loose[gaps[start]] = (new[change.new], look?.run)
            }
        }

        var result: [Self] = []
        var current = Self(paragraphs[0].name, attributes: paragraphs[0].attributes)
        /// A node of another paragraph brings the prefixes that this one declares.
        func write(_ node: Self, of paragraph: Self) {
            var node = node
            for item in paragraph.attributes where item.isNamespaceDeclaration && !current.attributes.contains(item)
                && node[attribute: item.name] == nil { node.attributes.append(item) }
            current.append(node)
        }
        func write(_ lines: [String], like template: Self?, of paragraph: Self) {
            for (number, line) in lines.enumerated() {
                if number > 0 {
                    let properties = current.firstChild(localName: "pPr")
                    if let end = paragraph.firstChild(localName: "endParaRPr") { write(end, of: paragraph) }
                    result.append(current)
                    current.children = properties.map { [.element($0)] } ?? []
                }
                if !line.isEmpty { write((template ?? Self(current.prefixed("r"))).run(with: line), of: paragraph) }
            }
        }

        var position = 0
        for (number, paragraph) in paragraphs.enumerated() {
            var isJoined = false
            if number > 0 {
                isJoined = removed.contains(position)
                position += 1
                if isJoined {
                    current.removeChildren("endParaRPr")
                } else {
                    result.append(current)
                    current = Self(paragraph.name, attributes: paragraph.attributes)
                }
            }
            for index in 0...paragraph.children.count {
                let place = Place(paragraph: number, child: index)
                if let (words, look) = loose[place] {
                    let source = look.map { paragraphs[$0.paragraph] } ?? paragraph
                    var template: Self?
                    if let look, case .element(let node) = source.children[look.child] { template = node }
                    write(words.lines, like: template, of: source)
                }
                guard index < paragraph.children.count else { break }
                guard case .element(let node) = paragraph.children[index] else {
                    current.children.append(paragraph.children[index])
                    continue
                }
                if isJoined, node.localName == "pPr" { continue }
                let isBreak = node.localName == "br"
                let start = position
                position += isBreak ? 1 : node.runText.unicodeScalars.count
                let range = start..<position, additions = added[place] ?? [:]
                let isIntact = !range.contains(where: removed.contains)
                if isBreak || (isIntact && additions.isEmpty) {
                    if isIntact { write(node, of: paragraph) }
                } else if isIntact, node.localName == "fld", additions.keys.allSatisfy({ $0 == start || $0 == position }) {
                    if let words = additions[start] { write(words.lines, like: node, of: paragraph) }
                    write(node, of: paragraph)
                    if let words = additions[position] { write(words.lines, like: node, of: paragraph) }
                } else {
                    var lines = [""]
                    for index in start...position {
                        if let words = additions[index]?.lines {
                            lines[lines.count - 1] += words[0]
                            lines += words.dropFirst()
                        }
                        if index < position, !removed.contains(index) { lines[lines.count - 1].unicodeScalars.append(letters[index].scalar) }
                    }
                    write(lines, like: node, of: paragraph)
                }
            }
        }
        result.append(current)
        let index = childIndex("p") ?? children.count
        children.removeAll { if case .element(let node) = $0 { node.localName == "p" } else { false } }
        children.insert(contentsOf: result.map { .element($0) }, at: index)
    }

    /// The words of a run or field, and nothing for other nodes.
    private var runText: String {
        localName == "r" || localName == "fld" ? firstChild(localName: "t")?.textContent ?? "" : ""
    }

    /// Where the first run of a paragraph would stand.
    private var textStart: Int { childIndex("pPr").map { $0 + 1 } ?? 0 }

    private func prefixed(_ name: String) -> String { prefix.map { $0 + ":" + name } ?? name }

    /// The run with other words, or a run that looks like the field.
    private func run(with text: String) -> Self {
        var run = self
        if localName == "fld" {
            run = Self(prefixed("r"), attributes: attributes.filter(\.isNamespaceDeclaration))
            run.children = children.filter { child in
                if case .element(let node) = child { ["rPr", "t"].contains(node.localName) } else { false }
            }
        }
        if let index = run.childIndex("t"), case .element(var words) = run.children[index] {
            words.children = [.text(text)]
            run.children[index] = .element(words)
        } else {
            run.append(Self(prefixed("t"), text: text))
        }
        return run
    }

    /// The places where two texts differ. Whole words are compared first, so that an equal word between two changes is found.
    private static func differences(
        from old: [Unicode.Scalar], to new: [Unicode.Scalar]
    ) -> [(old: Range<Int>, new: Range<Int>)] {
        /// Where each word begins, with the spaces behind it. A line break is a word.
        func words(_ text: [Unicode.Scalar]) -> [ArraySlice<Unicode.Scalar>] {
            var result: [ArraySlice<Unicode.Scalar>] = []
            var start = 0
            for index in text.indices.dropFirst() {
                let ends = text[index - 1] == " " && text[index] != " "
                guard ends || text[index] == "\n" || text[index - 1] == "\n" else { continue }
                result.append(text[start..<index])
                start = index
            }
            return text.isEmpty ? [] : result + [text[start...]]
        }
        let before = words(old), after = words(new)
        var removed: Set<Int> = [], inserted: Set<Int> = []
        // shortcut: longer texts are one difference, because the memory for more grows with the square of the words.
        if before.count + after.count <= 1_000 {
            for change in after.difference(from: before) {
                switch change {
                case .remove(let offset, _, _): removed.insert(offset)
                case .insert(let offset, _, _): inserted.insert(offset)
                }
            }
        } else {
            removed = Set(before.indices)
            inserted = Set(after.indices)
        }

        var result: [(old: Range<Int>, new: Range<Int>)] = []
        var (left, right, oldStart, newStart) = (0, 0, 0, 0)
        while left < before.count || right < after.count {
            var oldEnd = oldStart, newEnd = newStart
            var lostWords = 0, newWords = 0
            while removed.contains(left + lostWords) { lostWords += 1 }
            while inserted.contains(right + newWords) { newWords += 1 }
            // The same number of words takes their places one by one.
            if lostWords == newWords { (lostWords, newWords) = (min(1, lostWords), min(1, newWords)) }
            left += lostWords
            right += newWords
            if lostWords > 0 { oldEnd = before[left - 1].endIndex }
            if newWords > 0 { newEnd = after[right - 1].endIndex }
            if oldEnd > oldStart || newEnd > newStart {
                let next = (oldEnd, newEnd)
                while oldStart < oldEnd, newStart < newEnd, old[oldStart] == new[newStart] {
                    oldStart += 1
                    newStart += 1
                }
                while oldStart < oldEnd, newStart < newEnd, old[oldEnd - 1] == new[newEnd - 1] {
                    oldEnd -= 1
                    newEnd -= 1
                }
                result.append((oldStart..<oldEnd, newStart..<newEnd))
                (oldStart, newStart) = next
            }
            guard left < before.count, right < after.count, !removed.contains(left), !inserted.contains(right) else { continue }
            oldStart = before[left].endIndex
            newStart = after[right].endIndex
            left += 1
            right += 1
        }
        return result
    }
}

private extension ArraySlice<Unicode.Scalar> {
    var lines: [String] {
        split(separator: "\n", omittingEmptySubsequences: false).map { line in
            var text = String.UnicodeScalarView()
            text.append(contentsOf: line)
            return String(text)
        }
    }
}
