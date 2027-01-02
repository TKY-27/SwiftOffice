import SwiftOfficeCore
import SwiftOfficeRender

// MARK: - Entries of a Table of Contents

/// A paragraph of the table as the file stores it, up to the end of the field.
struct WordTOCLine {
    /// The text in order. `pageOf` is the bookmark whose page number a part shows.
    var parts: [(text: String, pageOf: String?)] = []
    /// The bookmark that the entry leads to.
    var target: String?
    /// The levels whose entries the field wants without page numbers (`\n`).
    var levelsWithoutNumber: ClosedRange<Int>?

    var text: String { parts.map(\.text).joined().trimmingCharacters(in: .whitespacesAndNewlines) }
}

/// Finds the headings that entries stand for.
private struct WordTOCHeadings {
    let headings: [WordHeadingRecord]
    private var byBookmark: [String: Int] = [:]
    /// Headings with the same text follow each other as in the document; the next one is last.
    private var byTitle: [String: [Int]]
    private var used: Set<Int> = []
    private let titles: Set<String>

    init(_ headings: [WordHeadingRecord], lines: [WordTOCLine]) {
        self.headings = headings
        byTitle = Dictionary(grouping: headings.indices.reversed()) { Self.words(headings[$0].title) }
        titles = Set(byTitle.keys)
        for (index, heading) in headings.enumerated() {
            for name in heading.bookmarks where byBookmark[name] == nil { byBookmark[name] = index }
        }
        used = Set(lines.compactMap { $0.target.flatMap { byBookmark[$0] } })
    }

    func heading(at bookmark: String?) -> WordHeadingRecord? {
        bookmark.flatMap { byBookmark[$0] }.map { headings[$0] }
    }

    /// What the title of a heading can be whose entry shows `columns`, which tabs separate: its number may stand before it.
    static func titles(in columns: [String]) -> [String] {
        let text = Self.words(columns.joined(separator: " "))
        var titles = [text]
        if columns.count > 1 { titles.append(Self.words(columns.dropFirst().joined(separator: " "))) }
        if let space = text.firstIndex(of: " "), text[..<space].contains(where: \.isNumber) {
            titles.append(String(text[text.index(after: space)...]))
        }
        return titles.filter { !$0.isEmpty }
    }

    /// Whether `columns` show the title of `heading` or, without one, of any heading.
    func show(_ columns: [String], heading: WordHeadingRecord?) -> Bool {
        let known = heading.map { [Self.words($0.title)] } ?? titles
        return !known.isDisjoint(with: Self.titles(in: columns))
    }

    mutating func heading(_ columns: [String]) -> WordHeadingRecord? {
        for title in Self.titles(in: columns) {
            while let index = byTitle[title]?.popLast() {
                if used.insert(index).inserted { return headings[index] }
            }
        }
        return nil
    }

    private static func words(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}

extension WordDocument {
    /// The entries that the file stores for a table of contents, as Word shows them until the user updates it, but with the
    /// numbers that pages have here. `nil` once a heading is new or has another text or style, because the entries are
    /// outdated then.
    private func storedTOC(of paragraph: WordParagraph, headings: [WordHeadingRecord]) -> [WordParagraph]? {
        guard let source = paragraph.source.value, headings.allSatisfy(\.isRead) else { return nil }
        var elements = source.core.filter { $0.localName == "p" }
        // The paragraph around the end of the field continues with the text below, which is a paragraph of its own.
        if source.split != nil, elements.last.map(WordPartReader.visibleTextBeforeTOCClose)?.isEmpty == true { elements.removeLast() }
        var lines = elements.map(WordPartReader.tocLine)
        let text = Self.tocText(in: paragraph)
        if text != Self.tocText(in: source.original) {
            // The text was replaced after loading.
            let filled = lines.indices.filter { !lines[$0].text.isEmpty }
            let texts = (text ?? "").split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            guard texts.count == filled.count else { return nil }
            for (index, text) in zip(filled, texts) where lines[index].text != text { lines[index].parts = [(text, nil)] }
        }
        let levelsWithoutNumber = lines.lazy.compactMap(\.levelsWithoutNumber).first
        var known = WordTOCHeadings(headings, lines: lines)
        let entries = zip(elements, lines).map { element, line -> WordParagraph in
            let (columns, heading) = Self.columns(of: line, levelsWithoutNumber: levelsWithoutNumber, headings: &known)
            let link = heading.map { "#\($0.anchor)" }
            let texts = columns.map { $0.isEmpty ? [] : [WordInline.text(WordRun($0, hyperlink: link))] }
            let properties = element.firstChild(localName: "pPr")
            let style = properties?.firstChild(localName: "pStyle")?.attribute(localName: "val")
            let indents = properties?.firstChild(localName: "ind")
            var entry = WordParagraph(
                content: Array(texts.joined(separator: [.tab])), style: style.map { .custom($0) } ?? .normal,
                indentLeft: indents?.points("left") ?? indents?.points("start"),
                tabStops: properties?.firstChild(localName: "tabs").map(WordPartReader.parseTabStops) ?? []
            )
            entry.layoutOrigin.value = .tableOfContents
            return entry
        }
        return entries.contains { !$0.content.isEmpty } ? entries : nil
    }

    private static func tocText(in paragraph: WordParagraph) -> String? {
        for case .field(let field) in paragraph.content {
            if case .toc = field.kind { return field.cachedResult }
        }
        return nil
    }

    /// What tabs separate in an entry, with the page number of its heading.
    private static func columns(
        of line: WordTOCLine, levelsWithoutNumber: ClosedRange<Int>?, headings: inout WordTOCHeadings
    ) -> (columns: [String], heading: WordHeadingRecord?) {
        func split(_ text: String) -> [String] {
            text.split(separator: "\t", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        }
        let bound = headings.heading(at: line.target)
        if line.parts.contains(where: { $0.pageOf != nil }) {
            let title = split(line.parts.map { $0.pageOf == nil ? $0.text : "" }.joined()).filter { !$0.isEmpty }
            let heading = bound ?? headings.heading(title)
            return (split(line.parts.map { part in
                guard let name = part.pageOf else { return part.text }
                return (headings.heading(at: name) ?? heading)?.pageLabel ?? part.text
            }.joined()), heading)
        }
        // Without a field, the last column can be a page number or belong to the title. Where both are possible, it stays.
        var columns = split(line.text)
        let (last, title) = (columns[columns.count - 1], Array(columns.dropLast()))
        let isNumber = isPageNumber(last, isBound: bound != nil) && !headings.show(columns, heading: bound)
            && (bound != nil || headings.show(title, heading: nil))
        let heading = bound ?? headings.heading(isNumber ? title : columns)
        if isNumber, let heading, levelsWithoutNumber?.contains(heading.level) != true { columns[columns.count - 1] = heading.pageLabel }
        return (columns, heading)
    }

    /// Digits. Letters can also be a word, such as "mix", unless a link says which heading the entry stands for.
    private static func isPageNumber(_ text: String, isBound: Bool) -> Bool {
        guard (1...12).contains(text.count) else { return false }
        let letters = Set(text.lowercased().filter(\.isLetter))
        return letters.isEmpty ? text.contains(where: \.isNumber) : isBound && (letters.count == 1 || letters.isSubset(of: "ivxlcdm"))
    }

    func expandTOCBlocks(
        in blocks: [WordBlock],
        headings: [WordHeadingRecord],
        textWidth: Double
    ) -> [WordBlock] {
        var expanded: [WordBlock] = []
        for block in blocks {
            guard case .paragraph(let para) = block else {
                expanded.append(block)
                continue
            }
            var tocLevel: Int?
            for inline in para.content {
                if case .field(let field) = inline, !field.isLocked, case .toc(let maxLvl) = field.kind {
                    tocLevel = maxLvl
                    break
                }
            }
            if tocLevel != nil, let entries = storedTOC(of: para, headings: headings) {
                expanded += entries.map(WordBlock.paragraph)
                continue
            }
            guard let maxLvl = tocLevel, !headings.isEmpty else {
                expanded.append(block)
                continue
            }
            let matching = headings.filter { $0.level <= maxLvl }
            if matching.isEmpty {
                expanded.append(block)
                continue
            }
            for item in matching {
                let indent = Double(max(0, item.level - 1)) * 14.0
                let linkTarget = "#\(item.anchor)"
                let entryPara = WordParagraph(
                    content: [
                        .text(WordRun(item.title, hyperlink: linkTarget)),
                        .tab,
                        .text(WordRun(item.pageLabel, hyperlink: linkTarget))
                    ],
                    indentLeft: indent,
                    tabStops: [WordTabStop(position: max(72, textWidth), alignment: .right, leader: .dot)]
                )
                expanded.append(.paragraph(entryPara))
            }
        }
        return expanded
    }
}

extension WordPartReader {
    /// What a paragraph of the table shows, up to the end of its field.
    static func visibleTextBeforeTOCClose(_ element: SwiftOfficeCore.XMLElement) -> String {
        tocLine(element).parts.map(\.text).joined()
    }

    /// `\n` omits the numbers of all levels, `\n "2-3"` those of some.
    private static func levelsWithoutNumber(_ words: [String]) -> ClosedRange<Int>? {
        guard let index = words.firstIndex(where: { $0.lowercased().hasPrefix("\\n") }) else { return nil }
        let own = words[index].dropFirst(2)
        let next = own.isEmpty && index + 1 < words.count && !words[index + 1].hasPrefix("\\") ? words[index + 1][...] : own
        let levels = next.split { !$0.isASCII || !$0.isNumber }.compactMap { Int($0) }
        guard let first = levels.first, let last = levels.last, first <= last else { return 1...9 }
        return first...last
    }

    static func tocLine(_ element: SwiftOfficeCore.XMLElement) -> WordTOCLine {
        var line = WordTOCLine()
        /// The fields around the current place and whether their results have begun.
        var fields: [(instruction: String, pageOf: String?, part: Int?, isResult: Bool)] = []
        var stopped = false

        func beginResult() {
            guard let instruction = fields.last?.instruction else { return }
            fields[fields.count - 1].isResult = true
            let words = instruction.split(whereSeparator: \.isWhitespace).map(String.init)
            switch words.first?.uppercased() {
            case "TOC": line.levelsWithoutNumber = levelsWithoutNumber(words)
            case "PAGEREF" where words.count > 1:
                fields[fields.count - 1].pageOf = words[1]
                line.target = line.target ?? words[1]
            case "HYPERLINK":
                let target = parseHyperlinkFieldTarget(instruction)
                if let target, target.hasPrefix("#") { line.target = String(target.dropFirst()) }
            default: break
            }
        }
        func show(_ text: String) {
            guard fields.allSatisfy(\.isResult) else { return }
            // The result of a field is one number, in however many runs.
            guard let field = fields.lastIndex(where: { $0.pageOf != nil }) else {
                line.parts.append((text, nil))
                return
            }
            if let part = fields[field].part {
                line.parts[part].text += text
            } else {
                fields[field].part = line.parts.count
                line.parts.append((text, fields[field].pageOf))
            }
        }
        func walk(_ el: SwiftOfficeCore.XMLElement) {
            guard !stopped else { return }
            switch el.localName {
            case "pPr", "rPr", "del", "moveFrom", "delInstrText":
                return
            case "instrText":
                if !fields.isEmpty { fields[fields.count - 1].instruction += el.textContent }
            case "fldChar":
                switch el.attribute(localName: "fldCharType") {
                case "begin": fields.append(("", nil, nil, false))
                case "separate": beginResult()
                case "end": if fields.popLast() == nil { stopped = true }
                default: break
                }
            case "fldSimple":
                fields.append((el.attribute(localName: "instr") ?? "", nil, nil, false))
                beginResult()
                el.elementChildren.forEach(walk)
                if !stopped { fields.removeLast() }
            case "hyperlink":
                if let anchor = el.attribute(localName: "anchor") { line.target = anchor }
                el.elementChildren.forEach(walk)
            case "t":
                show(el.textContent)
            case "tab", "ptab":
                show("\t")
            default:
                el.elementChildren.forEach(walk)
            }
        }
        walk(element)
        return line
    }
}
