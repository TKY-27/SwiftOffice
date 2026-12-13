import Foundation
import SwiftOfficeCore
import SwiftOfficeRender

// MARK: - Text Extraction Options

public struct WordTextOptions: Sendable, Hashable {
    public var includeHeadersAndFooters: Bool
    public var includeFootnotesAndEndnotes: Bool
    public var includeComments: Bool
    public var includeDeletedRevisions: Bool
    public var formatRubyWithParentheses: Bool
    public var evaluationDate: Date

    public init(
        includeHeadersAndFooters: Bool = false,
        includeFootnotesAndEndnotes: Bool = false,
        includeComments: Bool = false,
        includeDeletedRevisions: Bool = false,
        formatRubyWithParentheses: Bool = false,
        evaluationDate: Date = Date()
    ) {
        self.includeHeadersAndFooters = includeHeadersAndFooters
        self.includeFootnotesAndEndnotes = includeFootnotesAndEndnotes
        self.includeComments = includeComments
        self.includeDeletedRevisions = includeDeletedRevisions
        self.formatRubyWithParentheses = formatRubyWithParentheses
        self.evaluationDate = evaluationDate
    }
}

// MARK: - Single-Pass Simultaneous Text Editing

extension WordDocument {
    /// Replaces every occurrence of `target` in body, table, header, footer, note, and comment text,
    /// including matches that span differently formatted runs. Returns the number of replacements.
    @discardableResult
    public mutating func replaceText(_ target: String, with replacement: String) -> Int {
        guard !target.isEmpty else { return 0 }
        return replaceText([target: replacement])
    }

    /// Simultaneously replaces all placeholder tokens in a single forward pass without cascading
    /// re-substitution across body, tables, headers, footers, notes, and comments.
    @discardableResult
    public mutating func replaceText(_ replacements: [String: String]) -> Int {
        let probe = WordSubstitution(replacements: replacements, count: 0)
        guard !probe.plan.isEmpty else { return 0 }

        var count = 0
        var updatedSections = sections
        for idx in updatedSections.indices {
            updatedSections[idx].blocks = updatedSections[idx].blocks.map {
                $0.replacingText(using: probe, count: &count)
            }
            updatedSections[idx].header = updatedSections[idx].header?.map {
                $0.replacingText(using: probe, count: &count)
            }
            updatedSections[idx].footer = updatedSections[idx].footer?.map {
                $0.replacingText(using: probe, count: &count)
            }
            updatedSections[idx].firstPageHeader = updatedSections[idx].firstPageHeader?.map {
                $0.replacingText(using: probe, count: &count)
            }
            updatedSections[idx].firstPageFooter = updatedSections[idx].firstPageFooter?.map {
                $0.replacingText(using: probe, count: &count)
            }
            updatedSections[idx].evenPageHeader = updatedSections[idx].evenPageHeader?.map {
                $0.replacingText(using: probe, count: &count)
            }
            updatedSections[idx].evenPageFooter = updatedSections[idx].evenPageFooter?.map {
                $0.replacingText(using: probe, count: &count)
            }
        }
        sections = updatedSections

        for idx in footnotes.indices {
            footnotes[idx].blocks = footnotes[idx].blocks.map {
                $0.replacingText(using: probe, count: &count)
            }
        }
        for idx in endnotes.indices {
            endnotes[idx].blocks = endnotes[idx].blocks.map {
                $0.replacingText(using: probe, count: &count)
            }
        }
        for idx in comments.indices {
            comments[idx].blocks = comments[idx].blocks.map {
                $0.replacingText(using: probe, count: &count)
            }
        }

        if sourcePackage != nil, count > 0 {
            substitutions.append(WordSubstitution(replacements: probe.replacements, count: count))
            expectedPostSubstitutionSnapshot = WordSnapshotBox(WordContentSnapshot(from: self))
        }
        return count
    }
}

extension WordBlock {
    func replacingText(using substitution: WordSubstitution, count: inout Int) -> WordBlock {
        switch self {
        case .pageBreak:
            return self
        case .preserved(var node):
            let applied = substitution.apply(to: &node.xml)
            if applied > 0 {
                node.plainText = WordPlainText.extractXMLText(node.xml)
                count += applied
            }
            return .preserved(node)
        case .paragraph(var paragraph):
            paragraph.content = Self.replacing(in: paragraph.content, using: substitution, count: &count)
            return .paragraph(paragraph)
        case .table(var table):
            for row in table.rows.indices {
                for cell in table.rows[row].cells.indices {
                    table.rows[row].cells[cell].blocks = table.rows[row].cells[cell].blocks.map {
                        $0.replacingText(using: substitution, count: &count)
                    }
                }
            }
            return .table(table)
        }
    }

    /// Matches across each stretch of consecutive text runs; non-text items end a stretch.
    private static func replacing(
        in content: [WordInline],
        using substitution: WordSubstitution,
        count: inout Int
    ) -> [WordInline] {
        var result: [WordInline] = []
        var stretch: [WordRun] = []

        func flush() {
            guard !stretch.isEmpty else { return }
            let output = substitution.replace(stretch.map(\.text), count: &count)
            for (index, var run) in stretch.enumerated() where !output[index].isEmpty {
                run.text = output[index]
                result.append(.text(run))
            }
            stretch.removeAll(keepingCapacity: true)
        }

        for inline in content {
            switch inline {
            case .text(let run):
                stretch.append(run)
            case .revision(var rev) where rev.type == .insertion:
                flush()
                rev.content = replacing(in: rev.content, using: substitution, count: &count)
                result.append(.revision(rev))
            case .shape(var shape):
                flush()
                shape.textBlocks = shape.textBlocks.map {
                    $0.replacingText(using: substitution, count: &count)
                }
                result.append(.shape(shape))
            case .ruby(var ruby):
                flush()
                let (updatedBase, baseCount) = substitution.plan.apply(to: ruby.base)
                let (updatedPhonetic, phoneticCount) = substitution.plan.apply(to: ruby.phonetic)
                if baseCount > 0 || phoneticCount > 0 {
                    ruby.base = updatedBase
                    ruby.phonetic = updatedPhonetic
                    count += baseCount + phoneticCount
                }
                result.append(.ruby(ruby))
            case .math(var math):
                flush()
                if var preserved = math.preservedElement {
                    let applied = substitution.apply(to: &preserved.xml)
                    if applied > 0 {
                        preserved.plainText = WordMathCodec.extractText(from: preserved.xml)
                        math.text = preserved.plainText
                        math.preservedElement = preserved
                        count += applied
                    }
                } else {
                    let (updated, applied) = substitution.plan.apply(to: math.text)
                    if applied > 0 {
                        math.text = updated
                        count += applied
                    }
                }
                result.append(.math(math))
            case .preserved(var node):
                flush()
                let applied = substitution.apply(to: &node.xml)
                if applied > 0 {
                    node.plainText = WordPlainText.extractXMLText(node.xml)
                    count += applied
                }
                result.append(.preserved(node))
            default:
                flush()
                result.append(inline)
            }
        }
        flush()
        return result
    }
}

// MARK: - Plain Text

extension WordDocument {
    /// Body text: one line per paragraph, table cells separated by tabs.
    public func extractPlainText() -> String {
        WordPlainText.blocks(allBlocks)
    }

    public func extractPlainText(options: WordTextOptions) -> String {
        var parts: [String] = []
        if options.includeHeadersAndFooters {
            for sec in sections {
                for hf in [sec.firstPageHeader, sec.header, sec.evenPageHeader].compactMap({ $0 }) {
                    let text = WordPlainText.blocks(hf, options: options)
                    if !text.isEmpty { parts.append(text) }
                }
            }
        }
        parts.append(WordPlainText.blocks(allBlocks, options: options))
        if options.includeHeadersAndFooters {
            for sec in sections {
                for hf in [sec.firstPageFooter, sec.footer, sec.evenPageFooter].compactMap({ $0 }) {
                    let text = WordPlainText.blocks(hf, options: options)
                    if !text.isEmpty { parts.append(text) }
                }
            }
        }
        if options.includeFootnotesAndEndnotes {
            for note in footnotes {
                let text = WordPlainText.blocks(note.blocks, options: options)
                if !text.isEmpty { parts.append("[\(note.id)] \(text)") }
            }
            for note in endnotes {
                let text = WordPlainText.blocks(note.blocks, options: options)
                if !text.isEmpty { parts.append("[\(note.id)] \(text)") }
            }
        }
        if options.includeComments {
            for comment in comments {
                let text = WordPlainText.blocks(comment.blocks, options: options)
                if !text.isEmpty { parts.append("[\(comment.author)] \(text)") }
            }
        }
        return parts.joined(separator: "\n")
    }
}

enum WordPlainText {
    static func blocks(_ blocks: [WordBlock], options: WordTextOptions = WordTextOptions()) -> String {
        blocks.map { block in
            switch block {
            case .paragraph(let paragraph):
                inlines(paragraph.content, options: options)
            case .pageBreak:
                ""
            case .preserved(let node):
                node.plainText
            case .table(let table):
                table.rows.map { row in
                    row.cells.map { cell in
                        Self.blocks(cell.blocks, options: options).replacingOccurrences(of: "\n", with: " ")
                    }.joined(separator: "\t")
                }.joined(separator: "\n")
            }
        }.joined(separator: "\n")
    }

    static func inlines(_ content: [WordInline], options: WordTextOptions) -> String {
        content.reduce(into: "") { result, inline in
            switch inline {
            case .text(let run):
                result += run.text
            case .tab:
                result += "\t"
            case .lineBreak, .pageBreak, .columnBreak:
                result += "\n"
            case .field(let field):
                result += field.cachedResult ?? field.evaluatedText(evaluationDate: options.evaluationDate)
            case .ruby(let ruby):
                if options.formatRubyWithParentheses && !ruby.phonetic.isEmpty {
                    result += "\(ruby.base)(\(ruby.phonetic))"
                } else {
                    result += ruby.base
                }
            case .revision(let rev):
                if rev.type == .insertion || options.includeDeletedRevisions {
                    result += inlines(rev.content, options: options)
                }
            case .shape(let shape):
                let text = blocks(shape.textBlocks, options: options)
                if !text.isEmpty { result += text }
            case .math(let math):
                result += math.text
            case .preserved(let node):
                if !node.plainText.isEmpty { result += node.plainText }
            case .image, .footnoteReference, .endnoteReference, .commentReference, .chart:
                break
            }
        }
    }

    static func extractXMLText(_ element: SwiftOfficeCore.XMLElement) -> String {
        if element.localName == "oMath" || element.localName == "oMathPara" {
            return WordMathCodec.extractText(from: element)
        }
        var chunks: [String] = []
        func walk(_ el: SwiftOfficeCore.XMLElement) {
            switch el.localName {
            case "t":
                let text = el.textContent
                if !text.isEmpty { chunks.append(text) }
            case "oMath", "oMathPara":
                let math = WordMathCodec.extractText(from: el)
                if !math.isEmpty { chunks.append(math) }
            case "del", "moveFrom", "instrText", "delText":
                break
            default:
                el.elementChildren.forEach(walk)
            }
        }
        walk(element)
        return chunks.joined(separator: " ")
    }
}

// MARK: - Markdown

extension WordDocument {
    /// GitHub-flavored Markdown for the document body and any attached footnotes/endnotes.
    public func extractMarkdown() -> String {
        var md = WordMarkdown.blocks(allBlocks)
        if !footnotes.isEmpty {
            let notesMD = footnotes.map { note in
                let body = WordPlainText.blocks(note.blocks).replacingOccurrences(of: "\n", with: " ")
                return "[^\(note.id)]: \(body)"
            }.joined(separator: "\n")
            if !notesMD.isEmpty {
                md += (md.isEmpty ? "" : "\n\n") + notesMD
            }
        }
        if !endnotes.isEmpty {
            let notesMD = endnotes.map { note in
                let body = WordPlainText.blocks(note.blocks).replacingOccurrences(of: "\n", with: " ")
                return "[^en\(note.id)]: \(body)"
            }.joined(separator: "\n")
            if !notesMD.isEmpty {
                md += (md.isEmpty ? "" : "\n\n") + notesMD
            }
        }
        return md
    }
}

enum WordMarkdown {
    static func blocks(_ blocks: [WordBlock]) -> String {
        var output = ""
        var previousWasList = false
        for block in blocks {
            if case .preserved(let node) = block, node.plainText.isEmpty {
                continue
            }
            let (text, isList) = markdown(block)
            if !output.isEmpty { output += previousWasList && isList ? "\n" : "\n\n" }
            output += text
            previousWasList = isList
        }
        return output
    }

    private static func markdown(_ block: WordBlock) -> (String, isList: Bool) {
        switch block {
        case .pageBreak:
            return ("---", false)
        case .preserved(let node):
            return (escape(node.plainText), false)
        case .table(let table):
            return (self.table(table), false)
        case .paragraph(let paragraph):
            let text = inlines(paragraph.content)
            if let list = paragraph.list {
                let indent = String(repeating: "   ", count: min(max(list.level, 0), 8))
                return (indent + (list.kind == .bullet ? "- " : "1. ") + text, true)
            }
            switch paragraph.style {
            case .title: return ("# " + text, false)
            case .heading(let level): return (String(repeating: "#", count: min(max(level, 1), 6)) + " " + text, false)
            case .normal, .custom: return (text, false)
            }
        }
    }

    static func inlines(_ content: [WordInline]) -> String {
        var output = ""
        for inline in content {
            switch inline {
            case .text(let run):
                output += self.run(run)
            case .tab:
                output += " "
            case .lineBreak, .pageBreak, .columnBreak:
                output += "\\\n"
            case .image(let image):
                output += "![\(escape(image.altText ?? ""))](\(image.asset.suggestedFileName ?? "image"))"
            case .field(let field):
                output += escape(field.cachedResult ?? field.evaluatedText())
            case .ruby(let ruby):
                if ruby.phonetic.isEmpty {
                    output += escape(ruby.base)
                } else {
                    output += "<ruby>\(escape(ruby.base))<rt>\(escape(ruby.phonetic))</rt></ruby>"
                }
            case .footnoteReference(let id):
                output += "[^\(id)]"
            case .endnoteReference(let id):
                output += "[^en\(id)]"
            case .commentReference:
                break
            case .revision(let rev):
                if rev.type == .insertion {
                    output += inlines(rev.content)
                }
            case .shape(let shape):
                let shapeText = blocks(shape.textBlocks).replacingOccurrences(of: "\n", with: " ")
                if !shapeText.isEmpty { output += shapeText }
            case .chart(let wordChart):
                let label = wordChart.chart.title ?? wordChart.altText ?? "Chart"
                output += "*[\(escape(label))]*"
            case .math(let math):
                output += math.isDisplay ? "$$\(math.text)$$" : "$\(math.text)$"
            case .preserved(let node):
                if !node.plainText.isEmpty { output += escape(node.plainText) }
            }
        }
        return output
    }

    private static func run(_ run: WordRun) -> String {
        let core = run.text.trimmingCharacters(in: .whitespaces)
        guard !core.isEmpty else { return run.text }
        var text = escape(core)
        if run.format.strikethrough { text = "~~\(text)~~" }
        if run.format.italic { text = "*\(text)*" }
        if run.format.bold { text = "**\(text)**" }
        if let link = run.link {
            let safeTarget = link.replacingOccurrences(of: " ", with: "%20").replacingOccurrences(of: ")", with: "%29")
            text = "[\(text)](\(safeTarget))"
        }
        let leading = run.text.prefix { $0 == " " || $0 == "\t" }
        let trailing = run.text.reversed().prefix { $0 == " " || $0 == "\t" }
        return String(leading) + text + String(trailing)
    }

    private static func escape(_ text: String) -> String {
        var output = ""
        for character in text {
            if "\\`*_[]<>|#~".contains(character) { output.append("\\") }
            output.append(character)
        }
        return output
    }

    private static func table(_ table: WordTable) -> String {
        let columns = max(table.columnCount, 1)
        var lines: [String] = []
        for (index, row) in table.rows.enumerated() {
            var cells: [String] = []
            for cell in row.cells {
                let text = cell.verticalMerge == .continue ? "" : cell.blocks.compactMap { block -> String? in
                    if case .paragraph(let paragraph) = block { return inlines(paragraph.content) }
                    if case .table(let nested) = block {
                        return WordPlainText.blocks([.table(nested)]).replacingOccurrences(of: "\n", with: " ")
                    }
                    return nil
                }.joined(separator: "<br>")
                    .replacingOccurrences(of: "\\\n", with: "<br>")
                    .replacingOccurrences(of: "\n", with: " ")
                cells.append(text)
                cells += Array(repeating: "", count: max(cell.columnSpan, 1) - 1)
            }
            cells += Array(repeating: "", count: max(columns - cells.count, 0))
            lines.append("| " + cells.joined(separator: " | ") + " |")
            if index == 0 { lines.append("|" + String(repeating: " --- |", count: cells.count)) }
        }
        return lines.joined(separator: "\n")
    }
}

// MARK: - HTML

extension WordDocument {
    /// A standalone HTML5 page with inline styles and images embedded as data URIs.
    /// Links are limited to http(s), mailto, tel and in-document anchors.
    public func html() -> String {
        var html = WordHTML()
        if let header { html.output += "<header>\n"; html.blocks(header); html.output += "</header>\n" }
        html.output += "<main>\n"
        html.blocks(Self.preparingClickableTOCBlocks(allBlocks))
        if !footnotes.isEmpty || !endnotes.isEmpty {
            html.output += "<section class=\"footnotes\">\n<ol>\n"
            for note in footnotes {
                var inner = WordHTML()
                inner.blocks(note.blocks)
                html.output += "<li id=\"fn-\(note.id)\">\(inner.output)</li>\n"
            }
            for note in endnotes {
                var inner = WordHTML()
                inner.blocks(note.blocks)
                html.output += "<li id=\"en-\(note.id)\">\(inner.output)</li>\n"
            }
            html.output += "</ol>\n</section>\n"
        }
        html.output += "</main>\n"
        if let footer { html.output += "<footer>\n"; html.blocks(footer); html.output += "</footer>\n" }
        let page = pageSetup
        return """
        <!DOCTYPE html>
        <html>
        <head>
        <meta charset="utf-8">
        <title>\(WordHTML.escape(properties.title ?? ""))</title>
        <style>
        body { font-family: Calibri, Arial, sans-serif; font-size: 11pt;
          max-width: \(WordHTML.number(page.textWidth))pt; margin: \(WordHTML.number(page.margins.top))pt auto; }
        table { border-collapse: collapse; margin: 6pt 0; }
        td, th { padding: 2pt 5.4pt; vertical-align: top; text-align: left; }
        table.bordered td, table.bordered th { border: 1px solid #000; }
        .page-break { break-after: page; }
        </style>
        </head>
        <body>
        \(html.output)</body>
        </html>

        """
    }

    private static func preparingClickableTOCBlocks(_ blocks: [WordBlock]) -> [WordBlock] {
        let hasTOC = blocks.contains { block in
            guard case .paragraph(let para) = block else { return false }
            return para.content.contains { inline in
                if case .field(let f) = inline, case .toc = f.kind { return true }
                return false
            }
        }
        guard hasTOC else { return blocks }

        var headings: [(level: Int, title: String, anchor: String)] = []
        var anchored = blocks
        var tocCounter = 1
        for idx in anchored.indices {
            guard case .paragraph(var para) = anchored[idx],
                  case .heading(let lvl) = para.style else { continue }
            let title = para.plainText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty else { continue }
            let anchor: String
            if let existing = para.bookmarks.first {
                anchor = existing
            } else {
                anchor = "_Toc\(tocCounter)"
                tocCounter += 1
                para.bookmarks.append(anchor)
                anchored[idx] = .paragraph(para)
            }
            headings.append((min(max(lvl, 1), 9), title, anchor))
        }
        guard !headings.isEmpty else { return blocks }

        var expanded: [WordBlock] = []
        for block in anchored {
            guard case .paragraph(let para) = block else {
                expanded.append(block)
                continue
            }
            var maxLevel: Int?
            for inline in para.content {
                if case .field(let f) = inline, case .toc(let lvl) = f.kind {
                    maxLevel = lvl
                    break
                }
            }
            guard let maxLvl = maxLevel else {
                expanded.append(block)
                continue
            }
            let matching = headings.filter { $0.level <= maxLvl }
            if matching.isEmpty {
                expanded.append(block)
                continue
            }
            for item in matching {
                let entry = WordParagraph(
                    content: [.text(WordRun(item.title, link: "#\(item.anchor)"))],
                    indentLeft: Double(max(0, item.level - 1)) * 14.0
                )
                expanded.append(.paragraph(entry))
            }
        }
        return expanded
    }
}

struct WordHTML {
    var output = ""

    mutating func blocks(_ blocks: [WordBlock]) {
        var openLists: [WordListKind] = []
        func closeLists(to depth: Int) {
            while openLists.count > depth {
                output += openLists.removeLast() == .bullet ? "</li></ul>\n" : "</li></ol>\n"
            }
        }
        for block in blocks {
            guard case .paragraph(let paragraph) = block, let list = paragraph.list else {
                closeLists(to: 0)
                self.block(block)
                continue
            }
            let depth = min(max(list.level, 0), 8) + 1
            closeLists(to: depth)
            if openLists.count == depth, openLists.last != list.kind { closeLists(to: depth - 1) }
            if openLists.count == depth {
                output += "</li>\n"
            }
            while openLists.count < depth {
                openLists.append(list.kind)
                output += list.kind == .bullet ? "<ul>\n" : "<ol>\n"
                if openLists.count < depth { output += "<li>" }
            }
            output += "<li\(paragraphStyle(paragraph))>" + inlines(paragraph.content)
        }
        closeLists(to: 0)
    }

    private mutating func block(_ block: WordBlock) {
        switch block {
        case .pageBreak:
            output += "<div class=\"page-break\"></div>\n"
        case .preserved(let node):
            if !node.plainText.isEmpty {
                output += "<p>\(Self.escape(node.plainText))</p>\n"
            }
        case .table(let table):
            self.table(table)
        case .paragraph(let paragraph):
            let tag = switch paragraph.style {
            case .title: "h1"
            case .heading(let level): "h\(min(max(level, 1), 6))"
            case .normal, .custom: "p"
            }
            let idAttr = paragraph.bookmarks.first.map { " id=\"\(Self.escape($0))\"" } ?? ""
            let dirAttr = paragraph.isRightToLeft ? " dir=\"rtl\"" : ""
            let extraAnchors = paragraph.bookmarks.dropFirst()
                .map { "<a id=\"\(Self.escape($0))\"></a>" }
                .joined()
            let content = inlines(paragraph.content)
            let body = extraAnchors + (content.isEmpty ? "<br>" : content)
            output += "<\(tag)\(idAttr)\(dirAttr)\(paragraphStyle(paragraph))>\(body)</\(tag)>\n"
        }
    }

    private func paragraphStyle(_ paragraph: WordParagraph) -> String {
        var css: [String] = []
        if let alignment = paragraph.alignment { css.append("text-align: \(alignment.rawValue)") }
        if let before = paragraph.spacingBefore { css.append("margin-top: \(Self.number(before))pt") }
        if let after = paragraph.spacingAfter { css.append("margin-bottom: \(Self.number(after))pt") }
        if let line = paragraph.lineSpacing {
            switch paragraph.lineSpacingRule ?? .multiple {
            case .multiple: css.append("line-height: \(Self.number(line * 1.15))")
            case .exact, .atLeast: css.append("line-height: \(Self.number(line))pt")
            }
        }
        if let left = paragraph.indentLeft, paragraph.list == nil { css.append("margin-left: \(Self.number(left))pt") }
        if let right = paragraph.indentRight { css.append("margin-right: \(Self.number(right))pt") }
        if let first = paragraph.firstLineIndent, paragraph.list == nil { css.append("text-indent: \(Self.number(first))pt") }
        if let shd = paragraph.shadingColor.flatMap(WordXML.hexColor) { css.append("background-color: #\(shd)") }
        return css.isEmpty ? "" : " style=\"\(css.joined(separator: "; "))\""
    }

    func inlines(_ content: [WordInline]) -> String {
        var output = ""
        for inline in content {
            switch inline {
            case .text(let run):
                output += self.run(run)
            case .tab:
                output += "&emsp;"
            case .lineBreak:
                output += "<br>"
            case .pageBreak:
                output += "<br class=\"page-break\">"
            case .columnBreak:
                output += "<br class=\"column-break\">"
            case .image(let image):
                output += self.image(image)
            case .field(let field):
                let fakeRun = WordRun(field.cachedResult ?? field.evaluatedText(), format: field.format)
                output += self.run(fakeRun)
            case .ruby(let ruby):
                output += "<ruby>\(Self.escape(ruby.base))<rt>\(Self.escape(ruby.phonetic))</rt></ruby>"
            case .footnoteReference(let id):
                output += "<sup><a href=\"#fn-\(id)\">[\(id)]</a></sup>"
            case .endnoteReference(let id):
                output += "<sup><a href=\"#en-\(id)\">[\(id)]</a></sup>"
            case .commentReference:
                break
            case .revision(let rev):
                if rev.type == .insertion {
                    output += inlines(rev.content)
                }
            case .shape(let shape):
                var inner = WordHTML()
                inner.blocks(shape.textBlocks)
                output += "<span class=\"shape\">\(inner.output)</span>"
            case .chart(let wordChart):
                let frame = SlideFrame.pt(x: 0, y: 0, width: max(1, wordChart.width), height: max(1, wordChart.height))
                let page = OfficePage(
                    size: .pt(width: max(1, wordChart.width), height: max(1, wordChart.height)),
                    elements: [.chart(ChartElement(wordChart.chart, frame: frame))]
                )
                if let svgData = try? OfficePages([page]).export(.svg) {
                    output += String(decoding: svgData, as: UTF8.self)
                }
            case .math(let math):
                output += "<span class=\"math\">\(Self.escape(math.text))</span>"
            case .preserved(let node):
                if !node.plainText.isEmpty { output += Self.escape(node.plainText) }
            }
        }
        return output
    }

    private func run(_ run: WordRun) -> String {
        var text = Self.escape(run.text)
        let format = run.format
        var css: [String] = []
        if let font = format.fontName {
            let safe = font.filter { $0.isLetter || $0.isNumber || $0 == " " || $0 == "-" }
            if !safe.isEmpty { css.append("font-family: '\(safe)'") }
        }
        if let size = format.fontSize, size > 0 { css.append("font-size: \(Self.number(size))pt") }
        if let color = format.color.flatMap(WordXML.hexColor) { css.append("color: #\(color)") }
        if let highlight = format.highlightColor.flatMap(WordXML.hexColor) { css.append("background-color: #\(highlight)") }
        if format.smallCaps { css.append("font-variant: small-caps") }
        if format.allCaps { css.append("text-transform: uppercase") }
        if let spacing = format.characterSpacing, spacing != 0 { css.append("letter-spacing: \(Self.number(spacing))pt") }
        if !css.isEmpty { text = "<span style=\"\(css.joined(separator: "; "))\">\(text)</span>" }
        if format.verticalPosition == .superscript { text = "<sup>\(text)</sup>" }
        if format.verticalPosition == .subscript { text = "<sub>\(text)</sub>" }
        if format.strikethrough { text = "<s>\(text)</s>" }
        if format.underline { text = "<u>\(text)</u>" }
        if format.italic { text = "<em>\(text)</em>" }
        if format.bold { text = "<strong>\(text)</strong>" }
        if let link = run.link, Self.isSafeLink(link) { text = "<a href=\"\(Self.escape(link))\">\(text)</a>" }
        return text
    }

    private func image(_ image: WordImage) -> String {
        let format = image.asset.formatHint.flatMap { $0 == .unknown ? nil : $0 }
            ?? (try? image.asset.inspectMetadata())?.format
        guard let format, format != .unknown else { return "" }
        let alt = Self.escape(image.altText ?? "")
        return "<img src=\"data:\(format.mimeType);base64,\(image.asset.data.base64EncodedString())\" "
            + "alt=\"\(alt)\" style=\"width: \(Self.number(image.width))pt; height: \(Self.number(image.height))pt\">"
    }

    private mutating func table(_ table: WordTable) {
        let starts: [[Int]] = table.rows.map { row in
            var column = 0
            return row.cells.map { cell in defer { column += max(cell.columnSpan, 1) }; return column }
        }
        let clsAttr = table.hasBorders ? " class=\"bordered\"" : ""
        let dirAttr = table.isRightToLeft ? " dir=\"rtl\"" : ""
        output += "<table\(clsAttr)\(dirAttr)>\n"
        for (rowIndex, row) in table.rows.enumerated() {
            output += "<tr>"
            for (cellIndex, cell) in row.cells.enumerated() where cell.verticalMerge != .continue {
                let tag = row.isHeader ? "th" : "td"
                var attributes = ""
                if cell.columnSpan > 1 { attributes += " colspan=\"\(cell.columnSpan)\"" }
                if cell.verticalMerge == .restart {
                    let column = starts[rowIndex][cellIndex]
                    var span = 1
                    for below in (rowIndex + 1)..<table.rows.count {
                        guard let index = starts[below].firstIndex(of: column),
                              table.rows[below].cells[index].verticalMerge == .continue else { break }
                        span += 1
                    }
                    if span > 1 { attributes += " rowspan=\"\(span)\"" }
                }
                var cellCSS: [String] = []
                if let fill = cell.backgroundColor.flatMap(WordXML.hexColor) {
                    cellCSS.append("background-color: #\(fill)")
                }
                if let vAlign = cell.verticalAlignment {
                    let cssVal = vAlign == .center ? "middle" : vAlign.rawValue
                    cellCSS.append("vertical-align: \(cssVal)")
                }
                if !cellCSS.isEmpty {
                    attributes += " style=\"\(cellCSS.joined(separator: "; "))\""
                }
                var inner = WordHTML()
                inner.blocks(cell.blocks)
                output += "<\(tag)\(attributes)>\(inner.output)</\(tag)>"
            }
            output += "</tr>\n"
        }
        output += "</table>\n"
    }

    static func isSafeLink(_ link: String) -> Bool {
        if link.hasPrefix("#") { return true }
        guard let scheme = URL(string: link)?.scheme?.lowercased() else { return false }
        return ["http", "https", "mailto", "tel"].contains(scheme)
    }

    static func escape(_ text: String) -> String {
        var output = ""
        output.reserveCapacity(text.count)
        for character in text {
            switch character {
            case "&": output += "&amp;"
            case "<": output += "&lt;"
            case ">": output += "&gt;"
            case "\"": output += "&quot;"
            case "'": output += "&#39;"
            case "\n": output += "<br>"
            case "\t": output += "&emsp;"
            default: output.append(character)
            }
        }
        return output
    }

    static func number(_ value: Double) -> String {
        guard value.isFinite else { return "0" }
        let rounded = (value * 100).rounded() / 100
        return rounded == rounded.rounded() ? String(Int(rounded)) : String(rounded)
    }
}
