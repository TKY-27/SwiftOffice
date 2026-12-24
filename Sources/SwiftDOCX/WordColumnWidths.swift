import SwiftOfficeCore

/// Where the columns of a section stand on the page and how wide they are.
struct WordColumnWidths {
    let widths: [Double]
    /// From the left edge of the text.
    let starts: [Double]
    let isEven: Bool

    init(_ section: WordSection) {
        let columns = section.preservedSectPr?.firstChild(localName: "cols")
        let own = columns?.children(localName: "col") ?? []
        let isFromFile = columns?.attribute(localName: "num").flatMap(Int.init) == section.columnCount
        if isFromFile, own.count > 1, let columns, let equal = columns.attribute(localName: "equalWidth"), !WordXML.isOn(equal) {
            // Where the file gives fewer widths than columns, Word shows nothing useful in the others.
            let count = min(12, section.columnCount, own.count)
            let sizes = own.prefix(count).map { (width: max(18, $0.points("w") ?? 0), space: max(0, $0.points("space") ?? 0)) }
            widths = sizes.map(\.width)
            starts = sizes.indices.map { index in sizes[..<index].reduce(0) { $0 + $1.width + $1.space } }
            isEven = false
        } else {
            let count = max(1, min(12, section.columnCount))
            let gap = count > 1 ? max(0, section.columnSpacing) : 0
            let width = max(18, (section.pageSetup.textWidth - gap * Double(count - 1)) / Double(count))
            widths = Array(repeating: width, count: count)
            starts = (0..<count).map { Double($0) * (width + gap) }
            isEven = true
        }
    }
}

/// Where a line starts: in an inline of the paragraph, `units` of UTF-16 before its end counted over the text before it.
struct WordLinePosition {
    var inline: Int
    var units: Int
}

// MARK: - Paragraphs in Columns of Different Width

extension WordFlow {
    /// How often the rest of a paragraph is laid out again. Behind that, all its lines are as short as the narrowest column.
    private static let mostWidths = 8

    /// The text of runs as it is shown, with tabs and line ends on their own, so that it can be cut between lines.
    func separated(_ inlines: [WordInline], cascade: WordTextCascade) -> [WordInline] {
        inlines.flatMap { inline -> [WordInline] in
            guard case .text(let run) = inline else { return [inline] }
            let appearance = cascade.appearance(of: run.format, link: run.hyperlink)
            guard !appearance.isHidden else { return [] }
            var pieces: [String] = []
            for character in appearance.rendered(run.text) {
                let isAlone = character == "\t" || character.isNewline
                if isAlone || pieces.isEmpty || pieces[pieces.count - 1].last.map({ $0 == "\t" || $0.isNewline }) == true {
                    pieces.append(String(character))
                } else {
                    pieces[pieces.count - 1].append(character)
                }
            }
            return pieces.map {
                var piece = run
                piece.text = $0
                return .text(piece)
            }
        }
    }

    /// What is left of a paragraph from the start of a line. Its objects stand with the first lines already.
    func rest(of inlines: [WordInline], from start: WordLinePosition) -> [WordInline] {
        var result = Array(inlines[min(start.inline, inlines.count)...])
        var (index, units) = (start.inline - 1, start.units)
        while units > 0, index >= 0 {
            let inline = inlines[index]
            switch inline {
            case .text(var run):
                let count = run.text.utf16.count
                if count > units { run.text = String(decoding: Array(run.text.utf16.suffix(units)), as: UTF16.self) }
                result.insert(.text(run), at: 0)
                units -= count
            case .footnoteReference, .endnoteReference:
                result.insert(inline, at: 0)
                units -= noteLabel(inline).utf16.count
            case .preserved(let node) where !node.plainText.isEmpty:
                result.insert(inline, at: 0)
                units -= node.plainText.utf16.count
            default: break
            }
            index -= 1
        }
        return result.filter { WordFloatingObject($0) == nil }
    }

    /// Prepares the lines for the column that the text has come to.
    func continued(
        _ state: WordParagraphLayoutState, rules: WordParagraphBreakRules
    ) -> (WordParagraphLayoutState, WordParagraphBreakRules) {
        var (state, rules) = (state, rules)
        let round = rules.widthChanges + 1
        let next = round < Self.mostWidths ? width : columnWidths.min() ?? width
        rules.right += next - state.fullColumnWidth
        (rules.gapAbove, rules.widthChanges) = (0, round)
        state.resume(width: next)
        return (state, rules)
    }

    /// Lines that were made for another width cannot stand in this column.
    func needsNewLines(_ rules: WordParagraphBreakRules, laidOutFor width: Double) -> Bool {
        !columnWidths.isEmpty && rules.widthChanges < Self.mostWidths && width != self.width
    }
}

extension WordParagraphLayoutState {
    /// Goes on with the same paragraph in lines for another width.
    fileprivate mutating func resume(width: Double) {
        usableWidth = max(12, usableWidth + width - fullColumnWidth)
        fullColumnWidth = width
        indent = min(usableWidth - 1, indent)
        (firstIndent, marker) = (indent, nil)
        (lineColumns, lineEnds, nextInline, unitsLeft) = ([], [], 0, 0)
        (runs, pendingTab, firstLine) = ([], nil, true)
        (objects, hasObjects) = (WordColumn(), false)
    }
}
