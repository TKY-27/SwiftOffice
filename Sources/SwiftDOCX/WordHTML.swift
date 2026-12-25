import Foundation
import SwiftOfficeCore
import SwiftOfficeRender

// MARK: - Standalone HTML5 Exporter

extension WordDocument {
    /// A standalone HTML5 page with inline styles and images embedded as data URIs.
    /// Links are limited to http(s), mailto, tel and in-document anchors.
    public func html() throws -> String {
        let document = resolvingReferences().document
        let context = WordExportContext(document)
        var html = WordHTML(
            context: context, noteNumbers: WordNoteNumbers(sections: document.sections, settings: resolvedStyles.layout)
        )
        let layout = document.sections[0]
        html.sections(document.sections, hasDifferentEvenPages: document.hasDifferentEvenPages) {
            $0.notes(document.footnotes, className: "footnotes", id: "fn", numbers: $0.noteNumbers.footnotes)
            $0.notes(document.endnotes, className: "endnotes", id: "en", numbers: $0.noteNumbers.endnotes)
        }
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
        td, th { padding: 2pt 5.4pt; vertical-align: top; text-align: left; font-weight: normal; }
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

/// A header or footer of a section. Without pages, each one that pages would show is there once.
private struct WordExportedMargin: Equatable {
    /// `nil` for the one of ordinary pages.
    let kind: String?
    let blocks: [WordBlock]

    static func all(
        for section: WordSection, hasDifferentEvenPages: Bool,
        select: (_ hasDifferentEvenPages: Bool, _ isFirstInSection: Bool, _ page: Int) -> [WordBlock]?
    ) -> [WordExportedMargin] {
        let ordinary = select(false, false, 1)
        let first = section.hasDifferentFirstPage ? select(false, true, 1) : nil
        let even = hasDifferentEvenPages ? select(true, false, 2) : nil
        let all = [("first-page", first), (nil, ordinary), ("even-pages", even == ordinary ? nil : even)]
        return all.compactMap { kind, blocks in
            guard let blocks, !blocks.allSatisfy(\.isBlankLine) else { return nil }
            return WordExportedMargin(kind: kind, blocks: blocks)
        }
    }
}

private extension WordBlock {
    var isBlankLine: Bool {
        switch self {
        case .paragraph(let paragraph): paragraph.content.isEmpty && paragraph.list == nil
        case .table(let table): !table.hasBorders && table.rows.allSatisfy { $0.cells.allSatisfy { $0.blocks.allSatisfy(\.isBlankLine) } }
        case .pageBreak, .preserved: false
        }
    }
}

extension WordHTML {
    /// Writes headers where their section starts, and footers where the last section ends that has them.
    fileprivate mutating func sections(
        _ sections: [WordSection], hasDifferentEvenPages: Bool, notes: (inout WordHTML) -> Void
    ) {
        let bodies = Self.preparingClickableTOCBlocks(sections.map(\.blocks))
        var inherited = WordInheritedHeaderFooterState()
        var (headers, footers): ([WordExportedMargin], [WordExportedMargin]) = ([], [])
        // Sections without new headers and footers go on in the same text, so that their lists do too.
        var body: [WordBlock] = []
        for (index, section) in sections.enumerated() {
            inherited.update(from: section)
            let newHeaders = WordExportedMargin.all(for: section, hasDifferentEvenPages: hasDifferentEvenPages) {
                inherited.selectHeader(for: section, hasDifferentEvenPages: $0, isFirstInSection: $1, pageNum: $2)
            }
            let newFooters = WordExportedMargin.all(for: section, hasDifferentEvenPages: hasDifferentEvenPages) {
                inherited.selectFooter(for: section, hasDifferentEvenPages: $0, isFirstInSection: $1, pageNum: $2)
            }
            let added = newHeaders.filter { !headers.contains($0) }, ended = footers.filter { !newFooters.contains($0) }
            if !added.isEmpty || !ended.isEmpty {
                blocks(body)
                body = []
                margins(ended, tag: "footer")
                margins(added, tag: "header")
            }
            if index == 0 { output += "<main>\n" }
            body += bodies[index]
            (headers, footers) = (newHeaders, newFooters)
        }
        blocks(body)
        notes(&self)
        output += "</main>\n"
        margins(footers, tag: "footer")
    }

    private mutating func margins(_ margins: [WordExportedMargin], tag: String) {
        for margin in margins {
            var text = WordHTML(context: context.forOtherText, noteNumbers: noteNumbers)
            text.blocks(margin.blocks)
            output += "<\(tag)\(margin.kind.map { " class=\"\($0)\"" } ?? "")>\n\(text.output)</\(tag)>\n"
        }
    }

    fileprivate mutating func notes(_ notes: [WordNote], className: String, id: String, numbers: [Int: WordNoteNumbers.Number]) {
        guard !notes.isEmpty else { return }
        output += "<section class=\"\(className)\">\n<ol>\n"
        for note in notes {
            var inner = WordHTML(context: context.forOtherText)
            inner.blocks(note.blocks)
            output += "<li id=\"\(id)-\(note.id)\" \(Self.listNumber(numbers[note.id], id: note.id))>\(inner.output)</li>\n"
        }
        output += "</ol>\n</section>\n"
    }

    /// Links the entries of generated tables of contents. Takes and gives the blocks of each section.
    private static func preparingClickableTOCBlocks(_ sections: [[WordBlock]]) -> [[WordBlock]] {
        let hasTOC = sections.joined().contains { block in
            guard case .paragraph(let para) = block else { return false }
            return para.content.contains { inline in
                if case .field(let f) = inline, case .toc = f.kind { return true }
                return false
            }
        }
        guard hasTOC else { return sections }

        var headings: [(level: Int, title: String, anchor: String)] = []
        var anchored = sections
        var tocCounter = 1
        for section in anchored.indices {
            for idx in anchored[section].indices {
                guard case .paragraph(var para) = anchored[section][idx],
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
                    anchored[section][idx] = .paragraph(para)
                }
                headings.append((min(max(lvl, 1), 9), title, anchor))
            }
        }
        guard !headings.isEmpty else { return sections }
        return anchored.map { $0.flatMap { linkedEntries(for: $0, headings: headings) } }
    }

    /// The entries of a table of contents, or the block itself.
    private static func linkedEntries(
        for block: WordBlock, headings: [(level: Int, title: String, anchor: String)]
    ) -> [WordBlock] {
        guard case .paragraph(let para) = block else { return [block] }
        var maxLevel: Int?
        for inline in para.content {
            if case .field(let f) = inline, case .toc(let lvl) = f.kind {
                maxLevel = lvl
                break
            }
        }
        guard let maxLevel else { return [block] }
        let matching = headings.filter { $0.level <= maxLevel }
        return matching.isEmpty ? [block] : matching.map { item in
            .paragraph(WordParagraph(
                content: [.text(WordRun(item.title, hyperlink: "#\(item.anchor)"))],
                indentLeft: Double(max(0, item.level - 1)) * 14.0
            ))
        }
    }
}

struct WordHTML {
    var output = ""
    var context: WordExportContext
    var noteNumbers = WordNoteNumbers()

    /// A reference with a mark of its own, or in a format without numbers, links with an asterisk.
    private static func mark(_ number: WordNoteNumbers.Number?, id: Int) -> String {
        number.map { $0.label.isEmpty ? "*" : escapeText($0.label) } ?? String(id)
    }

    fileprivate static func listNumber(_ number: WordNoteNumbers.Number?, id: Int) -> String {
        guard let number else { return "value=\"\(id)\"" }
        guard let value = number.value, !number.label.isEmpty else { return "style=\"list-style-type:none\"" }
        let style = listStyle(number.label + ".", number: value).map { " style=\"list-style-type: \($0)\"" }
        return "value=\"\(value)\"\(style ?? "")"
    }

    /// The `list-style-type` for a marker, ready for an attribute, or `nil` for the one of browsers.
    private static func listStyle(_ marker: String, number: Int) -> String? {
        if marker == "\(number)." { return nil }
        let keywords = [
            ("lowerRoman", "lower-roman"), ("upperRoman", "upper-roman"), ("lowerLetter", "lower-alpha"), ("upperLetter", "upper-alpha")
        ]
        for (format, keyword) in keywords where marker == WordNumberingFormatter.formatNumber(number, format: format) + "." {
            return keyword
        }
        return listStyle(marker)
    }

    private static func listStyle(_ marker: String) -> String {
        if marker.isEmpty { return "none" }
        // Everything that could end the string or the attribute is written as a number.
        let text = marker.unicodeScalars.map { scalar in
            let isLetterOrDigit = scalar.properties.isAlphabetic || scalar.properties.numericType != nil
            return isLetterOrDigit || ".()-•◦▪– ".unicodeScalars.contains(scalar)
                ? String(scalar) : "\\\(String(scalar.value, radix: 16)) "
        }.joined()
        return "'\(text) '"
    }

    /// What browsers show for a list in so many others.
    private static func defaultBullet(depth: Int) -> String { ["•", "◦", "▪"][min(depth, 3) - 1] }

    mutating func blocks(_ blocks: [WordBlock]) {
        // `next` is the number that a browser gives to the next item.
        var openLists: [(kind: WordListKind, next: Int)] = []
        func closeLists(to depth: Int) {
            while openLists.count > depth {
                output += openLists.removeLast().kind == .bullet ? "</li></ul>\n" : "</li></ol>\n"
            }
        }
        var above: WordParagraphBox?
        for (index, block) in blocks.enumerated() {
            guard case .paragraph(let paragraph) = block else {
                closeLists(to: 0)
                context.counters.endAnonymousLists()
                above = nil
                self.block(block)
                continue
            }
            let cascade = context.cascade(for: paragraph)
            let box = WordParagraphBox(paragraph, cascade: cascade)
            let below = box == nil ? nil : self.box(of: blocks.dropFirst(index + 1).first)
            let borders = box.map { Self.borders($0.borders, isJoinedAbove: above == $0, isJoinedBelow: below == $0) } ?? []
            above = box
            let marker = context.marker(for: paragraph)
            guard let list = paragraph.list, let marker, !paragraph.isExportedHeading(with: marker) else {
                closeLists(to: 0)
                self.paragraph(paragraph, cascade: cascade, marker: marker?.text ?? "", borders: borders)
                continue
            }
            let depth = min(max(list.level, 0), 8) + 1
            closeLists(to: depth)
            if openLists.count == depth, openLists.last?.kind != list.kind || list.restartsNumbering {
                closeLists(to: depth - 1)
            }
            if openLists.count == depth {
                output += "</li>\n"
            }
            while openLists.count < depth {
                // A level that only holds a deeper one shows no marker.
                let isInner = openLists.count + 1 == depth
                let start = isInner ? marker.number ?? 1 : 1
                openLists.append((list.kind, isInner ? start : 2))
                output += list.kind == .bullet ? "<ul>\n" : start == 1 ? "<ol>\n" : "<ol start=\"\(start)\">\n"
                if !isInner { output += "<li style=\"list-style-type: none\">" }
            }
            var value = ""
            var style: String?
            if let number = marker.number {
                if openLists[depth - 1].next != number { value = " value=\"\(number)\"" }
                openLists[depth - 1].next = number == .max ? number : number + 1
                style = Self.listStyle(marker.text, number: number)
            } else if marker.text != Self.defaultBullet(depth: depth) {
                style = Self.listStyle(marker.text)
            }
            let css = style.map { ["list-style-type: \($0)"] } ?? []
            output += "<li\(value)\(paragraphStyle(paragraph, css + borders))>" + inlines(paragraph.content, WordExportText(cascade))
        }
        closeLists(to: 0)
    }

    private func box(of block: WordBlock?) -> WordParagraphBox? {
        guard case .paragraph(let paragraph) = block else { return nil }
        return WordParagraphBox(paragraph, cascade: context.cascade(for: paragraph))
    }

    /// Neighbours with the same lines stand in one box, as on pages.
    private static func borders(_ borders: WordBorders, isJoinedAbove: Bool, isJoinedBelow: Bool) -> [String] {
        var css: [String] = []
        func add(_ side: String, _ border: WordBorder?) {
            let thickness = WordBorder.thickness(border)
            guard let border, thickness > 0 else { return }
            let style = switch border.style {
            case .dotted: "dotted"
            case .dashed: "dashed"
            case .double, .triple: "double"
            case .none, .single, .thick, .wave: "solid"
            }
            css.append("border-\(side): \(number(max(0.5, thickness)))pt \(style) #\(border.color?.hexString ?? "000000")")
            if border.space > 0 { css.append("padding-\(side): \(number(border.space))pt") }
        }
        if isJoinedAbove { css.append("margin-top: 0") } else { add("top", borders.top) }
        if isJoinedBelow { css.append("margin-bottom: 0") } else { add("bottom", borders.bottom) }
        add("left", borders.left)
        add("right", borders.right)
        return css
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
        case .paragraph:
            break
        }
    }

    /// A paragraph outside of lists, or a heading, which keeps its number in the text.
    private mutating func paragraph(_ paragraph: WordParagraph, cascade: WordTextCascade, marker: String, borders: [String]) {
        let level = paragraph.exportedHeadingLevel
        let tag = level.map { "h\($0)" } ?? "p"
        let look = WordExportText(cascade, isHeading: level != nil)
        let idAttr = paragraph.bookmarks.first.map { " id=\"\(Self.escapeAttribute($0))\"" } ?? ""
        let dirAttr = paragraph.isRightToLeft == true ? " dir=\"rtl\"" : ""
        let extraAnchors = paragraph.bookmarks.dropFirst()
            .map { "<a id=\"\(Self.escapeAttribute($0))\"></a>" }
            .joined()
        let content = (marker.isEmpty ? "" : Self.escapeText(marker) + " ") + inlines(paragraph.content, look)
        let body = extraAnchors + (content.isEmpty ? "<br>" : content)
        let weight = level != nil && !look.isInBoldHeading ? ["font-weight: normal"] : []
        output += "<\(tag)\(idAttr)\(dirAttr)\(paragraphStyle(paragraph, weight + borders))>\(body)</\(tag)>\n"
    }

    /// `extra` comes last, so it wins.
    private func paragraphStyle(_ paragraph: WordParagraph, _ extra: [String] = []) -> String {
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
        css += extra
        return css.isEmpty ? "" : " style=\"\(css.joined(separator: "; "))\""
    }

    private func inlines(_ content: [WordInline], _ look: WordExportText) -> String {
        var output = ""
        for inline in content {
            switch inline {
            case .text(let run):
                // Hidden text is left out, not merely `display:none`, so that it never reaches the file.
                output += look.shown(run).map(self.run) ?? ""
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
                let run = WordRun(field.cachedResult ?? field.evaluatedText(), format: field.format)
                output += look.shown(run).map(self.run) ?? ""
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
                    output += inlines(rev.content, look)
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
        var text = WordHTML(context: context.forOtherText, noteNumbers: noteNumbers)
        return text.lines(blocks)
    }

    /// Text without elements that stand on their own.
    private mutating func lines(_ blocks: [WordBlock]) -> String {
        var lines: [String] = []
        for block in blocks {
            switch block {
            case .pageBreak:
                lines.append("<br class=\"page-break\">")
            case .preserved(let node):
                if !node.plainText.isEmpty { lines.append(Self.escapeText(node.plainText)) }
            case .paragraph(let paragraph):
                let marker = context.marker(for: paragraph).map { $0.text.isEmpty ? "" : Self.escapeText($0.text) + " " } ?? ""
                let content = marker + inlines(paragraph.content, WordExportText(context.cascade(for: paragraph)))
                let style = paragraphStyle(paragraph)
                lines.append(style.isEmpty ? content : "<span\(style)>\(content)</span>")
            case .table(let table):
                for row in table.rows {
                    var cells: [String] = []
                    for cell in row.cells where cell.verticalMerge != .continue { cells.append(self.lines(cell.blocks)) }
                    lines.append(cells.joined(separator: "&emsp;"))
                }
            }
        }
        return lines.joined(separator: "<br>")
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
        if format.isBold == false { css.append("font-weight: normal") }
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
        let conditions = context.conditions(of: table)
        let starts: [[Int]] = table.rows.map { row in
            var column = row.gridBefore
            return row.cells.map { cell in defer { column += cell.columnSpan }; return column }
        }
        var coveredByRow = Array(repeating: Set<Int>(), count: table.rows.count)
        let clsAttr = table.hasBorders ? " class=\"bordered\"" : ""
        let dirAttr = table.isRightToLeft ? " dir=\"rtl\"" : ""
        func skip(_ columns: Int) {
            if columns > 0 { output += "<td\(columns > 1 ? " colspan=\"\(columns)\"" : "") style=\"border: none\"></td>" }
        }
        output += "<table\(clsAttr)\(dirAttr)>\n"
        for (rowIndex, row) in table.rows.enumerated() {
            output += "<tr>"
            skip(row.gridBefore)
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
                let condition = conditions?[rowIndex][cellIndex]
                if let fill = (cell.backgroundColor ?? condition?.shadingColor)?.hexString {
                    cellCSS.append("background-color: #\(fill)")
                }
                // Text on a dark fill of the style is often white.
                if let color = condition?.text.last(where: { $0.color != nil })?.color?.hexString {
                    cellCSS.append("color: #\(color)")
                }
                if let vAlign = cell.verticalAlignment {
                    let cssVal = vAlign == .center ? "middle" : vAlign.rawValue
                    cellCSS.append("vertical-align: \(cssVal)")
                }
                if !cellCSS.isEmpty {
                    attributes += " style=\"\(cellCSS.joined(separator: "; "))\""
                }
                var inner = WordHTML(context: context, noteNumbers: noteNumbers)
                inner.context.tableStyle = condition?.text ?? []
                inner.blocks(cell.blocks)
                context.counters = inner.context.counters
                output += "<\(tag)\(attributes)>\(inner.output)</\(tag)>"
            }
            skip(row.gridAfter)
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
