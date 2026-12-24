import SwiftOfficeCore
import SwiftOfficeRender

// MARK: - Entries of a Table of Contents

extension WordDocument {
    /// The entries that the file stores for a table of contents, as Word shows them until the user updates it, but with the
    /// numbers that pages have here. `nil` once a heading is new or has other text, because the entries are outdated then.
    private func storedTOC(of paragraph: WordParagraph, headings: [WordHeadingRecord]) -> [WordParagraph]? {
        guard let source = paragraph.source.value, headings.allSatisfy(\.isRead) else { return nil }
        var elements = source.core.filter { $0.localName == "p" }
        // The paragraph around the end of the field continues with the text below, which is a paragraph of its own.
        if source.split != nil, elements.last.map(WordPartReader.visibleTextBeforeTOCClose)?.isEmpty == true { elements.removeLast() }
        // Headings with the same text follow each other as in the document.
        var places = Dictionary(grouping: headings.indices.reversed()) { headings[$0].title }
        let entries = elements.map { element -> WordParagraph in
            var parts = WordPartReader.visibleTextBeforeTOCClose(element).split(separator: "\t", omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            var match: Int?
            for part in parts where match == nil { match = places[part]?.popLast() }
            if let match, parts.count > 1 { parts[parts.count - 1] = headings[match].pageLabel }
            let link = match.map { "#\(headings[$0].anchor)" }
            let texts = parts.map { $0.isEmpty ? [] : [WordInline.text(WordRun($0, hyperlink: link))] }
            let properties = element.firstChild(localName: "pPr")
            let style = properties?.firstChild(localName: "pStyle")?.attribute(localName: "val")
            let indents = properties?.firstChild(localName: "ind")
            var entry = WordParagraph(
                content: Array(texts.joined(separator: [.tab])), style: style.map { .custom($0) } ?? .normal,
                indentLeft: indents?.points("left") ?? indents?.points("start"),
                tabStops: properties?.firstChild(localName: "tabs").map(WordPartReader.parseTabStops) ?? []
            )
            entry.isTOCEntry.value = true
            return entry
        }
        return entries.contains { !$0.content.isEmpty } ? entries : nil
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
                if case .field(let field) = inline, case .toc(let maxLvl) = field.kind {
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
        var result = ""
        var inInstruction = false
        var stopped = false
        var localDepth = 0

        func walk(_ el: SwiftOfficeCore.XMLElement) {
            guard !stopped else { return }
            switch el.localName {
            case "pPr", "rPr", "del", "moveFrom", "instrText", "delInstrText":
                return
            case "fldChar":
                switch el.attribute(localName: "fldCharType") {
                case "begin":
                    localDepth += 1
                    inInstruction = true
                case "separate":
                    inInstruction = false
                case "end":
                    if localDepth > 0 {
                        localDepth -= 1
                        inInstruction = false
                    } else {
                        stopped = true
                    }
                default:
                    break
                }
            case "t":
                if !inInstruction { result += el.textContent }
            case "tab", "ptab":
                if !inInstruction { result += "\t" }
            default:
                el.elementChildren.forEach(walk)
            }
        }
        walk(element)
        return result
    }
}
