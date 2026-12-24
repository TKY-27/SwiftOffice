import SwiftOfficeCore

extension XMLElement {
    /// Replaces the words of a text body that differ. Line breaks and the look of all other words stay. New words look
    /// like those that they replace, and a new line becomes a paragraph like the one that it was in.
    package mutating func replaceParagraphs(with text: String) {
        struct Letter {
            let scalar: Unicode.Scalar
            let paragraph: Int
            /// The run or line break it is in. `nil` for the step from the paragraph before.
            let child: Int?
        }
        struct Piece {
            let paragraph: Int
            let child: Int?
            var text: String
        }
        let paragraphs = children(localName: "p")
        let prefix = paragraphs.first.map { $0.prefix.map { $0 + ":" } ?? "" } ?? "a:"
        var letters: [Letter] = []
        for (number, paragraph) in paragraphs.enumerated() {
            if number > 0 { letters.append(Letter(scalar: "\n", paragraph: number, child: nil)) }
            for (index, child) in paragraph.elementChildren.enumerated() {
                let isRun = child.localName == "r" || child.localName == "fld"
                let words = isRun ? child.firstChild(localName: "t")?.textContent ?? "" : child.localName == "br" ? "\n" : ""
                letters += words.unicodeScalars.map { Letter(scalar: $0, paragraph: number, child: index) }
            }
        }

        var lines: [(paragraph: Int, pieces: [Piece])] = [(0, [])]
        func write(_ scalar: Unicode.Scalar, paragraph: Int, child: Int?) {
            var pieces = lines[lines.count - 1].pieces
            if let last = pieces.last, last.paragraph == paragraph, last.child == child {
                pieces[pieces.count - 1].text.unicodeScalars.append(scalar)
            } else {
                pieces.append(Piece(paragraph: paragraph, child: child, text: String(scalar)))
            }
            lines[lines.count - 1].pieces = pieces
        }
        func keep(_ range: Range<Int>) {
            for letter in letters[range] {
                if letter.child == nil {
                    lines.append((letter.paragraph, []))
                } else {
                    write(letter.scalar, paragraph: letter.paragraph, child: letter.child)
                }
            }
        }
        func isRun(_ letter: Letter) -> Bool {
            letter.child.map { paragraphs[letter.paragraph].elementChildren[$0].localName != "br" } ?? false
        }

        let new = Array(text.unicodeScalars)
        var position = 0
        for change in Self.differences(from: letters.map(\.scalar), to: new) {
            keep(position..<change.old.lowerBound)
            position = change.old.upperBound
            let before = letters[..<change.old.lowerBound].last(where: isRun)
            let after = letters[change.old.lowerBound...].first(where: isRun)
            let isLineStart = lines[lines.count - 1].pieces.isEmpty
            let look = letters[change.old].first(where: isRun) ?? (isLineStart ? after ?? before : before ?? after)
            for scalar in new[change.new] {
                if scalar == "\n" {
                    lines.append((lines[lines.count - 1].paragraph, []))
                } else {
                    write(scalar, paragraph: look?.paragraph ?? 0, child: look?.child)
                }
            }
        }
        keep(position..<letters.count)

        children.removeAll { if case .element(let node) = $0 { node.localName == "p" } else { false } }
        for line in lines {
            let old = paragraphs.isEmpty ? nil : paragraphs[line.paragraph]
            let words = line.pieces.map { piece -> XMLElement in
                let words = Self(prefix + "t", text: piece.text)
                guard let child = piece.child else { return Self(prefix + "r", [], elements: [words]) }
                var run = paragraphs[piece.paragraph].elementChildren[child]
                if let index = run.childIndex("t") { run.children[index] = .element(words) }
                return run
            }
            let first = [old?.firstChild(localName: "pPr")].compactMap { $0 }
            let last = [old?.firstChild(localName: "endParaRPr")].compactMap { $0 }
            append(Self(prefix + "p", [], elements: first + words + last))
        }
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
