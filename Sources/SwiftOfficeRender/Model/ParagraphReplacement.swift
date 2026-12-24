import SwiftOfficeCore

private struct ParagraphWriter {
    private(set) var finished: [XMLElement] = []
    var current: XMLElement

    init(like paragraph: XMLElement) {
        current = XMLElement(paragraph.name, attributes: paragraph.attributes)
    }

    mutating func begin(_ paragraph: XMLElement) {
        finished.append(current)
        current = XMLElement(paragraph.name, attributes: paragraph.attributes)
    }

    /// A node of another paragraph brings the prefixes that this one declares.
    mutating func write(_ node: XMLElement, of paragraph: XMLElement) {
        var node = node
        for item in paragraph.attributes where item.isNamespaceDeclaration && !current.attributes.contains(item)
            && node[attribute: item.name] == nil { node.attributes.append(item) }
        current.append(node)
    }

    mutating func write(_ lines: [String], like template: XMLElement?, of paragraph: XMLElement) {
        for (number, line) in lines.enumerated() {
            if number > 0 {
                let properties = current.firstChild(localName: "pPr")
                if let end = paragraph.firstChild(localName: "endParaRPr") { write(end, of: paragraph) }
                begin(current)
                if let properties { current.append(properties) }
            }
            if !line.isEmpty { write((template ?? XMLElement(current.prefixed("r"))).run(with: line), of: paragraph) }
        }
    }
}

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
                letters += node.bodyText.unicodeScalars.map { ($0, isBreak ? nil : place) }
                gaps += node.bodyText.unicodeScalars.map { _ in Place(paragraph: number, child: isBreak ? index + 1 : index) }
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

        var output = ParagraphWriter(like: paragraphs[0])
        var position = 0
        for (number, paragraph) in paragraphs.enumerated() {
            var isJoined = false
            if number > 0 {
                isJoined = removed.contains(position)
                position += 1
                if isJoined {
                    output.current.removeChildren("endParaRPr")
                } else {
                    output.begin(paragraph)
                }
            }
            for index in 0...paragraph.children.count {
                let place = Place(paragraph: number, child: index)
                if let (words, look) = loose[place] {
                    let source = look.map { paragraphs[$0.paragraph] } ?? paragraph
                    var template: Self?
                    if let look, case .element(let node) = source.children[look.child] { template = node }
                    output.write(words.lines, like: template, of: source)
                }
                guard index < paragraph.children.count else { break }
                guard case .element(let node) = paragraph.children[index] else {
                    output.current.children.append(paragraph.children[index])
                    continue
                }
                if isJoined, node.localName == "pPr" { continue }
                let start = position
                position += node.bodyText.unicodeScalars.count
                let range = start..<position, additions = added[place] ?? [:]
                let isIntact = !range.contains(where: removed.contains)
                if isIntact, additions.isEmpty {
                    output.write(node, of: paragraph)
                } else if node.localName == "br" {
                    continue
                } else if isIntact, node.localName == "fld", additions.keys.allSatisfy({ $0 == start || $0 == position }) {
                    if let words = additions[start] { output.write(words.lines, like: node, of: paragraph) }
                    output.write(node, of: paragraph)
                    if let words = additions[position] { output.write(words.lines, like: node, of: paragraph) }
                } else {
                    let lines = Self.lines(start...position, added: additions) { index in
                        index < position && !removed.contains(index) ? letters[index].scalar : nil
                    }
                    output.write(lines, like: node, of: paragraph)
                }
            }
        }
        let index = childIndex("p") ?? children.count
        children.removeAll { if case .element(let node) = $0 { node.localName == "p" } else { false } }
        children.insert(contentsOf: (output.finished + [output.current]).map { .element($0) }, at: index)
    }

    /// The kept letters of a run with the new words between them, which can begin new lines.
    private static func lines(
        _ range: ClosedRange<Int>, added: [Int: ArraySlice<Unicode.Scalar>], kept: (Int) -> Unicode.Scalar?
    ) -> [String] {
        var lines = [""]
        for index in range {
            if let words = added[index]?.lines {
                lines[lines.count - 1] += words[0]
                lines += words.dropFirst()
            }
            if let letter = kept(index) { lines[lines.count - 1].unicodeScalars.append(letter) }
        }
        return lines
    }

    /// What a run, field or line break adds to the text of its paragraph.
    private var bodyText: String {
        if localName == "br" { return "\n" }
        return localName == "r" || localName == "fld" ? firstChild(localName: "t")?.textContent ?? "" : ""
    }

    /// Where the first run of a paragraph would stand.
    private var textStart: Int { childIndex("pPr").map { $0 + 1 } ?? 0 }

    fileprivate func prefixed(_ name: String) -> String { prefix.map { $0 + ":" + name } ?? name }

    /// The run with other words, or a run that looks like the field.
    fileprivate func run(with text: String) -> Self {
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
