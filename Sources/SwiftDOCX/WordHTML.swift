import Foundation
import SwiftOfficeCore
import SwiftOfficeRender

// MARK: - Standalone HTML5 Exporter

extension WordDocument {
    /// A standalone HTML5 page with inline styles and images embedded as data URIs.
    /// Links are limited to http(s), mailto, tel and in-document anchors.
    public func html() throws -> String {
        let document = resolvingReferences().document
        let (footnotes, endnotes) = (document.footnotes, document.endnotes)
        var html = WordHTML()
        html.noteNumbers = WordNoteNumbers(sections: document.sections, settings: resolvedStyles.layout)
        let layout = sections[0]
        if let header = layout.header { html.output += "<header>\n"; html.blocks(header); html.output += "</header>\n" }
        html.output += "<main>\n"
        html.blocks(Self.preparingClickableTOCBlocks(document.blocks))
        if !footnotes.isEmpty {
            html.output += "<section class=\"footnotes\">\n<ol>\n"
            for note in footnotes {
                var inner = WordHTML()
                inner.blocks(note.blocks)
                let number = WordHTML.listNumber(html.noteNumbers.footnotes[note.id], id: note.id)
                html.output += "<li id=\"fn-\(note.id)\" \(number)>\(inner.output)</li>\n"
            }
            html.output += "</ol>\n</section>\n"
        }
        if !endnotes.isEmpty {
            html.output += "<section class=\"endnotes\">\n<ol>\n"
            for note in endnotes {
                var inner = WordHTML()
                inner.blocks(note.blocks)
                let number = WordHTML.listNumber(html.noteNumbers.endnotes[note.id], id: note.id)
                html.output += "<li id=\"en-\(note.id)\" \(number)>\(inner.output)</li>\n"
            }
            html.output += "</ol>\n</section>\n"
        }
        html.output += "</main>\n"
        if let footer = layout.footer { html.output += "<footer>\n"; html.blocks(footer); html.output += "</footer>\n" }
        let page = layout.pageSetup
        return """
        <!DOCTYPE html>
        <html>
        <head>
        <meta charset="utf-8">
        <title>\(WordHTML.escapePlainText(properties.title ?? ""))</title>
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
                    content: [.text(WordRun(item.title, hyperlink: "#\(item.anchor)"))],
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
    var noteNumbers = WordNoteNumbers()

    /// A reference with a mark of its own links with an asterisk, because the mark is text of its own.
    private static func mark(_ number: WordNoteNumbers.Number?, id: Int) -> String {
        number.map { $0.value.map(String.init) ?? "*" } ?? String(id)
    }

    fileprivate static func listNumber(_ number: WordNoteNumbers.Number?, id: Int) -> String {
        if let number, number.value == nil { return "style=\"list-style-type:none\"" }
        return "value=\"\(number?.value ?? id)\""
    }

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
            if openLists.count == depth, openLists.last != list.kind || list.restartsNumbering {
                closeLists(to: depth - 1)
            }
            if openLists.count == depth {
                output += "</li>\n"
            }
            while openLists.count < depth {
                openLists.append(list.kind)
                if list.kind == .bullet {
                    output += "<ul>\n"
                } else if let start = list.startAt, start != 1, openLists.count == depth {
                    output += "<ol start=\"\(start)\">\n"
                } else {
                    output += "<ol>\n"
                }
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
                output += "<p>\(Self.escapeText(node.plainText))</p>\n"
            }
        case .table(let table):
            self.table(table)
        case .paragraph(let paragraph):
            let tag = switch paragraph.style {
            case .title: "h1"
            case .heading(let level): "h\(min(max(level, 1), 6))"
            case .normal, .custom: "p"
            }
            let idAttr = paragraph.bookmarks.first.map { " id=\"\(Self.escapeAttribute($0))\"" } ?? ""
            let dirAttr = paragraph.isRightToLeft == true ? " dir=\"rtl\"" : ""
            let extraAnchors = paragraph.bookmarks.dropFirst()
                .map { "<a id=\"\(Self.escapeAttribute($0))\"></a>" }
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
        if let first = paragraph.firstLineIndent, paragraph.list == nil {
            css.append("text-indent: \(Self.number(first))pt")
        }
        if let shd = paragraph.shadingColor.flatMap(\.hexString) { css.append("background-color: #\(shd)") }
        return css.isEmpty ? "" : " style=\"\(css.joined(separator: "; "))\""
    }

    func inlines(_ content: [WordInline]) -> String {
        var output = ""
        for inline in content {
            switch inline {
            case .text(let run) where run.format.isHidden == true:
                break // omitted, not merely `display:none`, so hidden text never reaches exported HTML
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
            case .field(let field) where field.format.isHidden == true:
                break
            case .field(let field):
                let fakeRun = WordRun(field.cachedResult ?? field.evaluatedText(), format: field.format)
                output += self.run(fakeRun)
            case .ruby(let ruby):
                output += "<ruby>\(Self.escapeText(ruby.base))<rt>\(Self.escapeText(ruby.phonetic))</rt></ruby>"
            case .footnoteReference(let note):
                output += "<sup><a href=\"#fn-\(note.id)\">[\(Self.mark(noteNumbers.footnotes[note.id], id: note.id))]</a></sup>"
            case .endnoteReference(let note):
                output += "<sup><a href=\"#en-\(note.id)\">[\(Self.mark(noteNumbers.endnotes[note.id], id: note.id))]</a></sup>"
            case .commentReference:
                break
            case .revision(let rev):
                if rev.type == .insertion {
                    output += inlines(rev.content)
                }
            case .shape(let shape):
                let fill = shape.fillImage.flatMap(Self.dataURI).map { uri in
                    " style=\"display: inline-block; width: \(Self.number(shape.width))pt; min-height: \(Self.number(shape.height))pt; "
                        + "background: url(\(uri)) 0 0 / 100% 100%\""
                }
                output += "<span class=\"shape\"\(fill ?? "")>\(inlineBlocks(shape.textBlocks))</span>"
            case .chart(let wordChart):
                let frame = OfficeFrame.pt(x: 0, y: 0, width: max(1, wordChart.width), height: max(1, wordChart.height))
                let page = OfficePage(
                    size: .pt(width: max(1, wordChart.width), height: max(1, wordChart.height)),
                    elements: [.chart(ChartElement(wordChart.chart, frame: frame))]
                )
                if let svgData = try? OfficePages([page]).export(.svg) {
                    output += String(decoding: svgData, as: UTF8.self)
                }
            case .math(let math):
                if OMMLMathRenderer.hasStructuredConstructs(math.nodes) || math.preservedElement != nil {
                    output += "<span class=\"math\">\(math.mathML())</span>"
                } else {
                    output += "<span class=\"math\">\(Self.escapeText(math.text))</span>"
                }
            case .preserved(let node):
                output += Self.escapeText(SymbolFont.widespread(node.plainText, font: node.pictureFont))
            }
        }
        return output
    }

    private func inlineBlocks(_ blocks: [WordBlock]) -> String {
        blocks.compactMap { block -> String? in
            switch block {
            case .pageBreak:
                return "<br class=\"page-break\">"
            case .preserved(let node):
                return node.plainText.isEmpty ? nil : Self.escapeText(node.plainText)
            case .paragraph(let paragraph):
                let content = inlines(paragraph.content)
                let style = paragraphStyle(paragraph)
                return style.isEmpty ? content : "<span\(style)>\(content)</span>"
            case .table(let table):
                let rows = table.rows.map { row in
                    row.cells.filter { $0.verticalMerge != .continue }
                        .map { inlineBlocks($0.blocks) }
                        .joined(separator: "&emsp;")
                }
                return rows.joined(separator: "<br>")
            }
        }.joined(separator: "<br>")
    }

    private func run(_ run: WordRun) -> String {
        var text = Self.escapeText(SymbolFont.widespread(run.shownText, font: run.format.fontName))
        let format = run.format
        var css: [String] = []
        if let font = format.fontName {
            let safe = font.filter { $0.isLetter || $0.isNumber || $0 == " " || $0 == "-" }
            if !safe.isEmpty { css.append("font-family: '\(safe)'") }
        }
        if let size = format.fontSize, size > 0 { css.append("font-size: \(Self.number(size))pt") }
        if let color = format.color.flatMap(\.hexString) { css.append("color: #\(color)") }
        if let highlightColor = format.highlightColor.flatMap(\.hexString) {
            css.append("background-color: #\(highlightColor)")
        }
        if format.isSmallCaps == true { css.append("font-variant: small-caps") }
        if format.isAllCaps == true { css.append("text-transform: uppercase") }
        if let spacing = format.characterSpacing, spacing != 0 {
            css.append("letter-spacing: \(Self.number(spacing))pt")
        }
        if !css.isEmpty { text = "<span style=\"\(css.joined(separator: "; "))\">\(text)</span>" }
        if format.verticalPosition == .superscript { text = "<sup>\(text)</sup>" }
        if format.verticalPosition == .subscript { text = "<sub>\(text)</sub>" }
        if format.isStrikethrough == true { text = "<s>\(text)</s>" }
        if format.isUnderlined == true { text = "<u>\(text)</u>" }
        if format.isItalic == true { text = "<em>\(text)</em>" }
        if format.isBold == true { text = "<strong>\(text)</strong>" }
        if let link = run.hyperlink, Self.isSafeLink(link) {
            let href = Self.escapeAttribute(LinkSafety.pageAddress(link) ?? Self.sanitizeHref(link))
            text = "<a href=\"\(href)\">\(text)</a>"
        }
        return text
    }

    private static func dataURI(_ asset: ImageAsset) -> String? {
        let format = asset.formatHint.flatMap { $0 == .unknown ? nil : $0 } ?? (try? asset.metadata())?.format
        guard let format, format != .unknown else { return nil }
        return "data:\(format.mimeType);base64,\(asset.data.base64EncodedString())"
    }

    private func image(_ image: WordImage) -> String {
        guard let src = Self.dataURI(image.image) else { return "" }
        let alt = Self.escapeAttribute(image.altText ?? "")
        return "<img src=\"\(src)\" "
            + "alt=\"\(alt)\" style=\"width: \(Self.number(image.width))pt; height: \(Self.number(image.height))pt\">"
    }

    private mutating func table(_ table: WordTable) {
        let starts: [[Int]] = table.rows.map { row in
            var column = 0
            return row.cells.map { cell in defer { column += cell.columnSpan }; return column }
        }
        var coveredByRow = Array(repeating: Set<Int>(), count: table.rows.count)
        let clsAttr = table.hasBorders ? " class=\"bordered\"" : ""
        let dirAttr = table.isRightToLeft ? " dir=\"rtl\"" : ""
        output += "<table\(clsAttr)\(dirAttr)>\n"
        for (rowIndex, row) in table.rows.enumerated() {
            output += "<tr>"
            for (cellIndex, cell) in row.cells.enumerated() {
                let colStart = starts[rowIndex][cellIndex]
                let colSpan = cell.columnSpan
                let cellCols = colStart..<(colStart + colSpan)
                if cellCols.allSatisfy({ coveredByRow[rowIndex].contains($0) }) {
                    continue
                }
                let tag = row.isHeader ? "th" : "td"
                var attributes = colSpan > 1 ? " colspan=\"\(colSpan)\"" : ""
                if cell.verticalMerge == .continue {
                    output += "<\(tag)\(attributes)></\(tag)>"
                    continue
                }
                if cell.verticalMerge == .restart {
                    var span = 1
                    for below in (rowIndex + 1)..<table.rows.count {
                        guard Self.rowContinuesVerticalMerge(
                            row: table.rows[below],
                            rowStarts: starts[below],
                            colRange: cellCols
                        ) else { break }
                        span += 1
                    }
                    if span > 1 {
                        attributes += " rowspan=\"\(span)\""
                        for below in (rowIndex + 1)..<(rowIndex + span) {
                            for col in cellCols { coveredByRow[below].insert(col) }
                        }
                    }
                }
                var cellCSS: [String] = []
                if let fill = cell.backgroundColor.flatMap(\.hexString) {
                    cellCSS.append("background-color: #\(fill)")
                }
                if let vAlign = cell.verticalAlignment {
                    let cssVal = vAlign == .center ? "middle" : vAlign.rawValue
                    cellCSS.append("vertical-align: \(cssVal)")
                }
                if !cellCSS.isEmpty {
                    attributes += " style=\"\(cellCSS.joined(separator: "; "))\""
                }
                var inner = WordHTML(noteNumbers: noteNumbers)
                inner.blocks(cell.blocks)
                output += "<\(tag)\(attributes)>\(inner.output)</\(tag)>"
            }
            output += "</tr>\n"
        }
        output += "</table>\n"
    }

    private static func rowContinuesVerticalMerge(
        row: WordTableRow,
        rowStarts: [Int],
        colRange: Range<Int>
    ) -> Bool {
        var covered = Set<Int>()
        for (idx, cell) in row.cells.enumerated() {
            let start = rowStarts[idx]
            let end = start + cell.columnSpan
            guard end > colRange.lowerBound && start < colRange.upperBound else { continue }
            guard cell.verticalMerge == .continue,
                  start >= colRange.lowerBound,
                  end <= colRange.upperBound else {
                return false
            }
            for col in start..<end { covered.insert(col) }
        }
        return colRange.allSatisfy { covered.contains($0) }
    }

    static func isSafeLink(_ link: String) -> Bool {
        link.hasPrefix("#") || LinkSafety.exportAddress(link) != nil
    }

    static func sanitizeHref(_ raw: String) -> String {
        var out = ""
        out.reserveCapacity(raw.count)
        for scalar in raw.unicodeScalars {
            let v = scalar.value
            if v <= 0x20 || v == 0x7F {
                for byte in String(scalar).utf8 { out += String(format: "%%%02X", byte) }
            } else {
                out.unicodeScalars.append(scalar)
            }
        }
        return out
    }

    static func escapeText(_ text: String) -> String {
        var output = ""
        output.reserveCapacity(text.count)
        for character in text {
            switch character {
            case "&": output += "&amp;"
            case "<": output += "&lt;"
            case ">": output += "&gt;"
            case "\n": output += "<br>"
            case "\t": output += "&emsp;"
            default: output.append(character)
            }
        }
        return output
    }

    static func escapePlainText(_ text: String) -> String {
        var output = ""
        output.reserveCapacity(text.count)
        for character in text {
            switch character {
            case "&": output += "&amp;"
            case "<": output += "&lt;"
            case ">": output += "&gt;"
            case "\r\n", "\n", "\r": output += " "
            default: output.append(character)
            }
        }
        return output
    }

    static func escapeAttribute(_ text: String) -> String {
        var output = ""
        output.reserveCapacity(text.count)
        for character in text {
            switch character {
            case "&": output += "&amp;"
            case "<": output += "&lt;"
            case ">": output += "&gt;"
            case "\"": output += "&quot;"
            case "'": output += "&#39;"
            case "\n": output += "&#10;"
            case "\r": output += "&#13;"
            case "\t": output += "&#9;"
            case "\r\n": output += "&#13;&#10;"
            default: output.append(character)
            }
        }
        return output
    }

    static func number(_ value: Double) -> String {
        guard value.isFinite else { return "0" }
        guard abs(value) < 1e9 else { return String(clampedInt(value, min: -1_000_000_000, max: 1_000_000_000)) }
        let rounded = (value * 100).rounded() / 100
        return rounded == rounded.rounded() ? String(Int(rounded)) : String(rounded)
    }
}
