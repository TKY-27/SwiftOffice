import Foundation
import SwiftOfficeCore
import SwiftOfficeRender

// MARK: - Editing

extension WordDocument {
    /// Replaces every occurrence of `target` in body, table, header and footer text, including
    /// matches that span differently formatted runs (the replacement takes the format of the run
    /// where the match starts). Returns the number of replacements.
    @discardableResult
    public mutating func replaceText(_ target: String, with replacement: String) -> Int {
        guard !target.isEmpty else { return 0 }
        let pattern = Array(target)
        let replacementCharacters = Array(replacement)
        var count = 0
        blocks = blocks.map { $0.replacingText(pattern, with: replacementCharacters, count: &count) }
        header = header?.map { $0.replacingText(pattern, with: replacementCharacters, count: &count) }
        footer = footer?.map { $0.replacingText(pattern, with: replacementCharacters, count: &count) }
        if sourcePackage != nil, count > 0 {
            substitutions.append(WordSubstitution(target: target, replacement: replacement, count: count))
        }
        return count
    }
}

extension WordBlock {
    func replacingText(_ pattern: [Character], with replacement: [Character], count: inout Int) -> WordBlock {
        switch self {
        case .pageBreak:
            return self
        case .paragraph(var paragraph):
            paragraph.content = Self.replacing(in: paragraph.content, pattern, with: replacement, count: &count)
            return .paragraph(paragraph)
        case .table(var table):
            for row in table.rows.indices {
                for cell in table.rows[row].cells.indices {
                    table.rows[row].cells[cell].blocks = table.rows[row].cells[cell].blocks.map {
                        $0.replacingText(pattern, with: replacement, count: &count)
                    }
                }
            }
            return .table(table)
        }
    }

    /// Matches across each stretch of consecutive text runs; tabs, breaks and images end a stretch.
    private static func replacing(
        in content: [WordInline], _ pattern: [Character], with replacement: [Character], count: inout Int
    ) -> [WordInline] {
        var result: [WordInline] = []
        var stretch: [WordRun] = []
        func flush() {
            guard !stretch.isEmpty else { return }
            let output = WordSubstitution.replace(
                stretch.map(\.text), pattern: pattern, replacement: replacement, count: &count
            )
            for (index, var run) in stretch.enumerated() where !output[index].isEmpty {
                run.text = output[index]
                result.append(.text(run))
            }
            stretch.removeAll()
        }
        for inline in content {
            if case .text(let run) = inline {
                stretch.append(run)
            } else {
                flush()
                result.append(inline)
            }
        }
        flush()
        return result
    }
}

// MARK: - Plain text

extension WordDocument {
    /// Body text: one line per paragraph, table cells separated by tabs.
    public func extractPlainText() -> String {
        WordPlainText.blocks(blocks)
    }
}

enum WordPlainText {
    static func blocks(_ blocks: [WordBlock]) -> String {
        blocks.map { block in
            switch block {
            case .paragraph(let paragraph): paragraph.plainText
            case .pageBreak: ""
            case .table(let table):
                table.rows.map { row in
                    row.cells.map { cell in
                        Self.blocks(cell.blocks).replacingOccurrences(of: "\n", with: " ")
                    }.joined(separator: "\t")
                }.joined(separator: "\n")
            }
        }.joined(separator: "\n")
    }
}

// MARK: - Markdown

extension WordDocument {
    /// GitHub-flavored Markdown for the body. Images become `![alt](file name)` references
    /// without embedded data.
    public func extractMarkdown() -> String {
        WordMarkdown.blocks(blocks)
    }
}

enum WordMarkdown {
    static func blocks(_ blocks: [WordBlock]) -> String {
        var output = ""
        var previousWasList = false
        for block in blocks {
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
            case .text(let run): output += self.run(run)
            case .tab: output += " "
            case .lineBreak, .pageBreak: output += "\\\n"
            case .image(let image):
                output += "![\(escape(image.altText ?? ""))](\(image.asset.suggestedFileName ?? "image"))"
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
        if let link = run.link { text = "[\(text)](\(link.replacingOccurrences(of: " ", with: "%20").replacingOccurrences(of: ")", with: "%29")))" }
        // Emphasis markers must hug the text, so surrounding spaces stay outside them.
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
                    if case .table(let nested) = block { return WordPlainText.blocks([.table(nested)]).replacingOccurrences(of: "\n", with: " ") }
                    return nil
                }.joined(separator: "<br>").replacingOccurrences(of: "\\\n", with: "<br>").replacingOccurrences(of: "\n", with: " ")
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
        html.blocks(blocks)
        html.output += "</main>\n"
        if let footer { html.output += "<footer>\n"; html.blocks(footer); html.output += "</footer>\n" }
        let page = pageSetup
        return """
        <!DOCTYPE html>
        <html>
        <head>
        <meta charset="utf-8">
        <title></title>
        <style>
        body { font-family: Calibri, Arial, sans-serif; font-size: 11pt; max-width: \(WordHTML.number(page.textWidth))pt; margin: \(WordHTML.number(page.margins.top))pt auto; }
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
        case .table(let table):
            self.table(table)
        case .paragraph(let paragraph):
            let tag = switch paragraph.style {
            case .title: "h1"
            case .heading(let level): "h\(min(max(level, 1), 6))"
            case .normal, .custom: "p"
            }
            let content = inlines(paragraph.content)
            output += "<\(tag)\(paragraphStyle(paragraph))>\(content.isEmpty ? "<br>" : content)</\(tag)>\n"
        }
    }

    private func paragraphStyle(_ paragraph: WordParagraph) -> String {
        var css: [String] = []
        if let alignment = paragraph.alignment { css.append("text-align: \(alignment.rawValue)") }
        if let before = paragraph.spacingBefore { css.append("margin-top: \(Self.number(before))pt") }
        if let after = paragraph.spacingAfter { css.append("margin-bottom: \(Self.number(after))pt") }
        if let line = paragraph.lineSpacing { css.append("line-height: \(Self.number(line * 1.15))") }
        if let left = paragraph.indentLeft, paragraph.list == nil { css.append("margin-left: \(Self.number(left))pt") }
        if let first = paragraph.firstLineIndent, paragraph.list == nil { css.append("text-indent: \(Self.number(first))pt") }
        return css.isEmpty ? "" : " style=\"\(css.joined(separator: "; "))\""
    }

    func inlines(_ content: [WordInline]) -> String {
        var output = ""
        for inline in content {
            switch inline {
            case .text(let run): output += self.run(run)
            case .tab: output += "&emsp;"
            case .lineBreak: output += "<br>"
            case .pageBreak: output += "<br class=\"page-break\">"
            case .image(let image): output += self.image(image)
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
        // Grid column of every cell, so vertical merges can become rowspans.
        let starts: [[Int]] = table.rows.map { row in
            var column = 0
            return row.cells.map { cell in defer { column += max(cell.columnSpan, 1) }; return column }
        }
        output += table.hasBorders ? "<table class=\"bordered\">\n" : "<table>\n"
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
                if let fill = cell.backgroundColor.flatMap(WordXML.hexColor) { attributes += " style=\"background-color: #\(fill)\"" }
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
