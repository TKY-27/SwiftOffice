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
        /// Where a new run would stand behind each letter, and the last run before it.
        var gaps: [(place: Place, look: Place?)] = [(Place(paragraph: 0, child: paragraphs[0].textStart), nil)]
        var lastRun: Place?
        for (number, paragraph) in paragraphs.enumerated() {
            if number > 0 {
                letters.append(("\n", nil))
                gaps.append((Place(paragraph: number, child: paragraph.textStart), lastRun))
            }
            for (index, child) in paragraph.children.enumerated() {
                guard case .element(let node) = child else { continue }
                let place = Place(paragraph: number, child: index), isBreak = node.localName == "br"
                letters += node.bodyText.unicodeScalars.map { ($0, isBreak ? nil : place) }
                if !isBreak, !node.bodyText.isEmpty { lastRun = place }
                gaps += node.bodyText.unicodeScalars.map { _ in (Place(paragraph: number, child: index + 1), lastRun) }
            }
        }

        let new = Array(text.lineEndsAsNewlines.unicodeScalars)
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
            } else if let index = start > 0 ? start - 1 : letters.indices.first, let run = letters[index].run {
                added[run, default: [:]][start] = new[change.new]
            } else {
                loose[gaps[start].place] = (new[change.new], end < letters.count ? letters[end].run ?? gaps[start].look : gaps[start].look)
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

    /// The places where two texts differ, with as many equal letters between them as possible.
    ///
    /// `difference(from:)` finds as many, but which ones depends on the version of Swift, and so would the look of a title.
    private static func differences(
        from old: [Unicode.Scalar], to new: [Unicode.Scalar]
    ) -> [(old: Range<Int>, new: Range<Int>)] {
        let start = zip(old, new).prefix { $0 == $1 }.count
        let end = zip(old.dropFirst(start).reversed(), new.dropFirst(start).reversed()).prefix { $0 == $1 }.count
        let (oldEnd, newEnd) = (old.count - end, new.count - end)
        let width = newEnd - start + 1
        // shortcut: larger differences count as one, because the table below would need too much memory.
        if Int64(oldEnd - start) * Int64(width) > 4_000_000 { return [(start..<oldEnd, start..<newEnd)] }

        /// How many letters can stay from a position in `old` (rows) and in `new` (columns) on.
        var common = [Int32](repeating: 0, count: (oldEnd - start + 1) * width)
        func cell(_ left: Int, _ right: Int) -> Int { (left - start) * width + right - start }
        for left in (start..<oldEnd).reversed() {
            for right in (start..<newEnd).reversed() {
                common[cell(left, right)] = old[left] == new[right] ? common[cell(left + 1, right + 1)] + 1
                    : max(common[cell(left + 1, right)], common[cell(left, right + 1)])
            }
        }
        var result: [(old: Range<Int>, new: Range<Int>)] = []
        var left = start, right = start
        while left < oldEnd || right < newEnd {
            let (oldStart, newStart) = (left, right)
            while left < oldEnd || right < newEnd, !(left < oldEnd && right < newEnd && old[left] == new[right]) {
                if right == newEnd || (left < oldEnd && common[cell(left + 1, right)] >= common[cell(left, right + 1)]) {
                    left += 1
                } else {
                    right += 1
                }
            }
            if left > oldStart || right > newStart { result.append((oldStart..<left, newStart..<right)) }
            if left < oldEnd, right < newEnd {
                left += 1
                right += 1
            }
        }
        return result
    }
}

extension String {
    /// The text with `\n` for each line end. XML has no vertical tab, which PowerPoint copies for a line break in a title.
    package var lineEndsAsNewlines: String {
        replacingOccurrences(of: "\r\n|[\r\u{B}\u{C}]", with: "\n", options: .regularExpression)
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
