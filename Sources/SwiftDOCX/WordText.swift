import Foundation
import SwiftOfficeCore
import SwiftOfficeRender

// MARK: - Single-Pass Text Editing

extension WordTableRow {
    /// Replaces the keys in the text of all cells, as `WordDocument.replaceText(_:)` does. Use it to fill copies of one
    /// row of a template. Returns the number of replacements.
    @discardableResult
    public mutating func replaceText(_ replacements: [String: String]) -> Int {
        let probe = WordSubstitution(replacements: replacements)
        guard !probe.plan.isEmpty else { return 0 }
        var count = 0
        for index in cells.indices {
            cells[index].blocks = cells[index].blocks.map { $0.replacingText(using: probe, count: &count) }
        }
        return count
    }
}

extension WordDocument {
    /// Replaces every occurrence of `target` in body, table, header, footer, note, and comment text,
    /// including matches that span differently formatted runs. Returns the number of replacements.
    @discardableResult
    public mutating func replaceText(_ target: String, with replacement: String) -> Int {
        guard !target.isEmpty else { return 0 }
        return replaceText([target: replacement])
    }

    /// Simultaneously replaces all placeholder tokens in a single forward pass without cascading
    /// re-substitution across body, tables, headers, footers, notes, comments, SDTs, and shape textboxes.
    @discardableResult
    public mutating func replaceText(_ replacements: [String: String]) -> Int {
        let probe = WordSubstitution(replacements: replacements)
        guard !probe.plan.isEmpty else { return 0 }

        if sourcePackage != nil && canSurgicallyPatchSource {
            let currentSnapshot = WordContentSnapshot(from: self)
            if substitutions.isEmpty {
                if let imported = importedSnapshot?.snapshot, !currentSnapshot.isAsRead(imported) {
                    canSurgicallyPatchSource = false
                }
            } else if let expected = expectedPostSubstitutionSnapshot?.snapshot, !currentSnapshot.isAsRead(expected) {
                canSurgicallyPatchSource = false
            }
        }

        var count = 0
        var expected: [String: Int] = [:]
        var updatedSections = sections
        for idx in updatedSections.indices {
            updatedSections[idx].blocks = updatedSections[idx].blocks.map {
                $0.replacingText(using: probe, count: &expected["document", default: 0])
            }
            for (slot, key) in WordSection.headerFooterSlots {
                guard let blocks = updatedSections[idx][keyPath: key] else { continue }
                var matches = 0
                updatedSections[idx][keyPath: key] = blocks.map { $0.replacingText(using: probe, count: &matches) }
                count += matches
                // A shared header appears several times in the model but only once in the package.
                if let path = updatedSections[idx].preservedHeaderFooters[slot]?.partPath {
                    let part = OPCPackage.canonicalKey(path)
                    if let previous = expected[part], previous != matches { canSurgicallyPatchSource = false }
                    expected[part] = matches
                } else if matches > 0 {
                    canSurgicallyPatchSource = false
                }
            }
        }
        sections = updatedSections
        count += expected["document", default: 0]

        for idx in footnotes.indices {
            footnotes[idx].blocks = footnotes[idx].blocks.map {
                $0.replacingText(using: probe, count: &expected["footnotes", default: 0])
            }
        }
        for idx in endnotes.indices {
            endnotes[idx].blocks = endnotes[idx].blocks.map {
                $0.replacingText(using: probe, count: &expected["endnotes", default: 0])
            }
        }
        for idx in comments.indices {
            comments[idx].blocks = comments[idx].blocks.map {
                $0.replacingText(using: probe, count: &expected["comments", default: 0])
            }
        }
        count += expected["footnotes", default: 0] + expected["endnotes", default: 0] + expected["comments", default: 0]

        if sourcePackage != nil, count > 0 {
            var substitution = probe
            substitution.matches = expected.filter { $0.value > 0 }
            substitutions.append(substitution)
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

    /// Matches across each stretch of consecutive text runs, expanding `\n` and `\t` into
    /// `.lineBreak` and `.tab` inlines so the in-memory model matches surgical XML patching.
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
            for (index, run) in stretch.enumerated() where !output[index].isEmpty {
                result += expandReplacedRun(template: run, newText: output[index])
            }
            stretch.removeAll(keepingCapacity: true)
        }

        for inline in content {
            switch inline {
            case .text(let run):
                stretch.append(run)
            case .field(var field):
                flush()
                if let cached = field.cachedResult {
                    let (updatedCached, c) = substitution.plan.apply(to: cached)
                    if c > 0 {
                        field.cachedResult = updatedCached
                        count += c
                    }
                }
                result.append(.field(field))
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
                replaceInMath(&math, using: substitution, count: &count)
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

    private static func expandReplacedRun(template: WordRun, newText: String) -> [WordInline] {
        guard newText.contains(where: { $0.isNewline || $0 == "\t" }) else {
            var updated = template
            updated.text = newText
            return [.text(updated)]
        }
        var items: [WordInline] = []
        var segment = ""
        func flushSegment() {
            guard !segment.isEmpty else { return }
            var segRun = template
            segRun.text = segment
            items.append(.text(segRun))
            segment.removeAll(keepingCapacity: true)
        }
        for ch in newText {
            switch ch {
            case "\t":
                flushSegment()
                items.append(.tab)
            case "\n", "\r\n", "\r":
                flushSegment()
                items.append(.lineBreak)
            default:
                segment.append(ch)
            }
        }
        flushSegment()
        return items
    }

    private static func replaceInMath(
        _ math: inout WordMath,
        using substitution: WordSubstitution,
        count: inout Int
    ) {
        if var preserved = math.preservedElement {
            let applied = substitution.apply(to: &preserved.xml)
            if applied > 0 {
                preserved.plainText = WordMathCodec.extractText(from: preserved.xml)
                math.nodes = OMMLSerializer.parse(preserved.xml)
                math.preservedElement = preserved
                count += applied
            }
        } else {
            var nodeMatches = 0
            math.nodes = replaceInOMMLNodes(math.nodes, using: substitution, count: &nodeMatches)
            if nodeMatches > 0 {
                count += nodeMatches
            } else {
                let (updated, applied) = substitution.plan.apply(to: math.text)
                if applied > 0 {
                    math.text = updated
                    count += applied
                }
            }
        }
    }

    private static func replaceInOMMLNodes(
        _ nodes: [OMMLNode],
        using sub: WordSubstitution,
        count: inout Int
    ) -> [OMMLNode] {
        nodes.map { node in
            func mapList(_ list: [OMMLNode]) -> [OMMLNode] {
                replaceInOMMLNodes(list, using: sub, count: &count)
            }
            switch node {
            case .run(let txt, let st):
                let (u, c) = sub.plan.apply(to: txt)
                count += c
                return .run(text: u, style: st)
            case .fraction(let num, let den, let t):
                return .fraction(numerator: mapList(num), denominator: mapList(den), type: t)
            case .superscript(let b, let p):
                return .superscript(base: mapList(b), sup: mapList(p))
            case .subscriptNode(let b, let s):
                return .subscriptNode(base: mapList(b), sub: mapList(s))
            case .subSuperscript(let b, let s, let p):
                return .subSuperscript(base: mapList(b), sub: mapList(s), sup: mapList(p))
            case .preSubSuperscript(let s, let p, let b):
                return .preSubSuperscript(sub: mapList(s), sup: mapList(p), base: mapList(b))
            case .radical(let d, let r):
                return .radical(degree: d.map { mapList($0) }, radicand: mapList(r))
            case .nary(let sym, let s, let p, let body, let loc):
                return .nary(
                    symbol: sym,
                    sub: s.map { mapList($0) },
                    sup: p.map { mapList($0) },
                    body: mapList(body),
                    limitLocation: loc
                )
            case .delimiter(let o, let cl, let sep, let elems):
                return .delimiter(open: o, close: cl, separator: sep, elements: elems.map { mapList($0) })
            case .matrix(let rows):
                return .matrix(rows: rows.map { row in row.map { mapList($0) } })
            case .equationArray(let eqs):
                return .equationArray(equations: eqs.map { mapList($0) })
            case .functionApply(let fn, let arg):
                return .functionApply(name: mapList(fn), argument: mapList(arg))
            case .limitLower(let b, let l):
                return .limitLower(base: mapList(b), limit: mapList(l))
            case .limitUpper(let b, let l):
                return .limitUpper(base: mapList(b), limit: mapList(l))
            case .accent(let ch, let b):
                return .accent(character: ch, base: mapList(b))
            case .bar(let pos, let b):
                return .bar(position: pos, base: mapList(b))
            case .box(let opts, let b):
                return .box(options: opts, base: mapList(b))
            case .groupChar(let ch, let pos, let vj, let b):
                return .groupChar(character: ch, position: pos, verticalJustification: vj, base: mapList(b))
            case .phantom(let opts, let b):
                return .phantom(options: opts, base: mapList(b))
            }
        }
    }
}

// MARK: - Plain Text

extension WordDocument {
    /// Body text: one line per paragraph, table cells separated by tabs. `options` add what is not body text.
    public func plainText(options: PlainTextOptions = PlainTextOptions()) -> String {
        let context = WordExportContext(self)
        func text(_ blocks: [WordBlock]) -> String { WordPlainText.blocks(blocks, options: options, context: context) }
        var parts: [String] = []
        if options.includesHeadersAndFooters {
            for sec in sections {
                for hf in [sec.firstPageHeader, sec.header, sec.evenPageHeader].compactMap({ $0 }) {
                    let content = text(hf)
                    if !content.isEmpty { parts.append(content) }
                }
            }
        }
        parts.append(text(blocks))
        if options.includesHeadersAndFooters {
            for sec in sections {
                for hf in [sec.firstPageFooter, sec.footer, sec.evenPageFooter].compactMap({ $0 }) {
                    let content = text(hf)
                    if !content.isEmpty { parts.append(content) }
                }
            }
        }
        if options.includesFootnotesAndEndnotes {
            for note in footnotes {
                let content = text(note.blocks)
                if content.contains(where: { !$0.isWhitespace }) { parts.append("[\(note.id)] \(content)") }
            }
            for note in endnotes {
                let content = text(note.blocks)
                if content.contains(where: { !$0.isWhitespace }) { parts.append("[\(note.id)] \(content)") }
            }
        }
        if options.includesComments {
            for comment in comments {
                let content = text(comment.blocks)
                if content.contains(where: { !$0.isWhitespace }) { parts.append("[\(comment.author)] \(content)") }
            }
        }
        return parts.joined(separator: "\n")
    }
}

enum WordPlainText {
    static func blocks(
        _ blocks: [WordBlock],
        options: PlainTextOptions = PlainTextOptions(),
        context: WordExportContext? = nil
    ) -> String {
        var context = context?.forOtherText
        return self.blocks(blocks, options: options, context: &context)
    }

    private static func blocks(
        _ blocks: [WordBlock],
        options: PlainTextOptions,
        context: inout WordExportContext?
    ) -> String {
        blocks.map { block in
            switch block {
            case .paragraph(let paragraph):
                let body = inlines(paragraph.content, options: options, context: context, cascade: context?.cascade(for: paragraph))
                guard options.includesListMarkers, let marker = context?.marker(for: paragraph), !marker.text.isEmpty else {
                    return body
                }
                return "\(marker.text) \(body)"
            case .pageBreak:
                context?.counters.endAnonymousLists()
                return ""
            case .preserved(let node):
                context?.counters.endAnonymousLists()
                return node.plainText
            case .table(let table):
                context?.counters.endAnonymousLists()
                let (outer, conditions) = (context?.tableStyle ?? [], context?.conditions(of: table))
                defer { context?.tableStyle = outer }
                return table.rows.enumerated().map { rowIndex, row in
                    row.grid.text(in: row, separator: "\t") { index, cell in
                        context?.tableStyle = conditions?[rowIndex][index].text ?? []
                        return Self.blocks(cell.blocks, options: options, context: &context)
                            .replacingOccurrences(of: "\n", with: " ")
                    }
                }.joined(separator: "\n")
            }
        }.joined(separator: "\n")
    }

    private static func inlines(
        _ content: [WordInline], options: PlainTextOptions, context: WordExportContext?, cascade: WordTextCascade?
    ) -> String {
        func isHidden(_ format: WordRunFormat) -> Bool { cascade?.emphasis(of: format).isHidden ?? (format.isHidden == true) }
        return content.reduce(into: "") { result, inline in
            switch inline {
            case .text(let run) where isHidden(run.format):
                break
            case .text(let run):
                result += run.shownText
            case .tab:
                result += "\t"
            case .lineBreak, .pageBreak, .columnBreak:
                result += "\n"
            case .field(let field) where isHidden(field.format):
                break
            case .field(let field):
                result += field.cachedResult ?? field.evaluatedText(evaluationDate: options.evaluationDate)
            case .ruby(let ruby):
                if options.showsRubyInParentheses && !ruby.phonetic.isEmpty {
                    result += "\(ruby.base)(\(ruby.phonetic))"
                } else {
                    result += ruby.base
                }
            case .revision(let rev):
                if rev.type == .insertion || options.includesDeletedText {
                    result += inlines(rev.content, options: options, context: context, cascade: cascade)
                }
            case .shape(let shape):
                let text = blocks(shape.textBlocks, options: options, context: context)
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
                if el.prefix != "a" {
                    let text = el.textContent
                    if !text.isEmpty { chunks.append(text) }
                }
            case "oMath", "oMathPara":
                let math = WordMathCodec.extractText(from: el)
                if !math.isEmpty { chunks.append(math) }
            case "del", "moveFrom", "instrText", "delInstrText", "delText":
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
    public func markdown() -> String {
        let document = resolvingReferences().document
        let context = WordExportContext(document)
        var body = WordMarkdown(context: context)
        var parts = [body.blocks(document.blocks)]
        for (prefix, notes) in [("", document.footnotes), ("en", document.endnotes)] where !notes.isEmpty {
            parts.append(notes.map { note in
                var text = WordMarkdown(context: context)
                return "[^\(prefix)\(note.id)]: \(text.singleLineBlocks(note.blocks))"
            }.joined(separator: "\n"))
        }
        return parts.filter { !$0.isEmpty }.joined(separator: "\n\n")
    }
}

struct WordMarkdown {
    var context: WordExportContext

    mutating func blocks(_ blocks: [WordBlock]) -> String {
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

    private mutating func markdown(_ block: WordBlock) -> (String, isList: Bool) {
        switch block {
        case .pageBreak:
            context.counters.endAnonymousLists()
            return ("---", false)
        case .preserved(let node):
            context.counters.endAnonymousLists()
            return (Self.escape(node.plainText), false)
        case .table(let table):
            context.counters.endAnonymousLists()
            return (self.table(table), false)
        case .paragraph(let paragraph):
            let marker = context.marker(for: paragraph)
            if let level = paragraph.exportedHeadingLevel, paragraph.isExportedHeading(with: marker) {
                let text = Self.marked(inlines(of: paragraph, isHeading: true), marker?.text)
                return (String(repeating: "#", count: level) + " " + Self.collapseNewlines(text), false)
            }
            guard let marker, !marker.text.isEmpty else {
                return (inlines(of: paragraph), false)
            }
            // Markdown has no other markers than these, so others stand in the text of an item.
            let own = marker.number == nil ? "-" : Self.isListNumber(marker.text) ? marker.text : "- " + Self.escape(marker.text)
            let indent = String(repeating: "   ", count: min(max(paragraph.list?.level ?? 0, 0), 8))
            return (indent + own + " " + inlines(of: paragraph), true)
        }
    }

    /// `1.` or `1)`, with up to nine digits.
    private static func isListNumber(_ marker: String) -> Bool {
        let digits = marker.dropLast()
        return (marker.last == "." || marker.last == ")") && (1...9).contains(digits.count)
            && digits.allSatisfy { ("0"..."9").contains($0) }
    }

    /// Text with the marker of a list in it, where Markdown has no lists.
    private static func marked(_ text: String, _ marker: String?) -> String {
        guard let marker, !marker.isEmpty else { return text }
        return escape(marker) + " " + text
    }

    private mutating func marked(_ paragraph: WordParagraph) -> String {
        Self.marked(inlines(of: paragraph), context.marker(for: paragraph)?.text)
    }

    private func inlines(of paragraph: WordParagraph, isHeading: Bool = false) -> String {
        inlines(paragraph.content, WordExportText(context.cascade(for: paragraph), isHeading: isHeading))
    }

    private func inlines(_ content: [WordInline], _ look: WordExportText) -> String {
        var output = ""
        // Neighbouring runs of one look stand between one pair of signs: `**a****b**` is not bold.
        var pending: (run: WordRun, text: String)?
        func flush() {
            if let (run, text) = pending { output += Self.text(text, like: run) }
            pending = nil
        }
        func add(_ run: WordRun) {
            guard let run = look.shown(run) else { return }
            if let last = pending?.run, last.hyperlink == run.hyperlink, last.format.isBold == run.format.isBold,
               last.format.isItalic == run.format.isItalic, last.format.isStrikethrough == run.format.isStrikethrough {
                pending?.text += run.shownText
            } else {
                flush()
                pending = (run, run.shownText)
            }
        }
        for inline in content {
            switch inline {
            case .text(let run):
                add(run)
                continue
            case .field(let field):
                add(WordRun(field.cachedResult ?? field.evaluatedText(), format: field.format))
                continue
            case .commentReference:
                continue
            default:
                flush()
            }
            switch inline {
            case .text, .field, .commentReference:
                break
            case .tab:
                output += " "
            case .lineBreak, .pageBreak, .columnBreak:
                output += "\\\n"
            case .image(let image):
                let alt = Self.collapseNewlines(Self.escape(image.altText ?? ""))
                let target = Self.encodeURLTarget(Self.safeImageTarget(image.image.suggestedFileName))
                output += "![\(alt)](\(target))"
            case .ruby(let ruby):
                if ruby.phonetic.isEmpty {
                    output += Self.escape(ruby.base)
                } else {
                    output += "<ruby>\(Self.escape(ruby.base))<rt>\(Self.escape(ruby.phonetic))</rt></ruby>"
                }
            case .footnoteReference(let reference):
                output += "[^\(reference.id)]"
            case .endnoteReference(let reference):
                output += "[^en\(reference.id)]"
            case .revision(let rev):
                if rev.type == .insertion {
                    output += inlines(rev.content, look)
                }
            case .shape(let shape):
                var box = WordMarkdown(context: context.forOtherText)
                output += box.singleLineBlocks(shape.textBlocks)
            case .chart(let wordChart):
                let label = Self.collapseNewlines(Self.escape(wordChart.chart.title ?? wordChart.altText ?? "Chart"))
                output += "*[\(label)]*"
            case .math(let math):
                let tex = math.latex()
                output += math.isDisplay ? "$$\(tex)$$" : "$\(tex)$"
            case .preserved(let node):
                if !node.plainText.isEmpty { output += Self.escape(node.plainText) }
            }
        }
        flush()
        return output
    }

    private static func text(_ shown: String, like run: WordRun) -> String {
        let core = shown.trimmingCharacters(in: .whitespaces)
        guard !core.isEmpty else { return shown }
        var text = escape(core)
        if run.format.isStrikethrough == true { text = "~~\(text)~~" }
        if run.format.isItalic == true { text = "*\(text)*" }
        if run.format.isBold == true { text = "**\(text)**" }
        if let link = run.hyperlink, link.hasPrefix("#") || LinkSafety.exportAddress(link) != nil {
            text = "[\(collapseNewlines(text))](\(encodeURLTarget(link)))"
        }
        let leading = shown.prefix { $0 == " " || $0 == "\t" }
        let trailing = shown.reversed().prefix { $0 == " " || $0 == "\t" }
        return String(leading) + text + String(trailing)
    }

    private static func escape(_ text: String) -> String {
        var output = ""
        for character in text {
            if "\\`*_[]<>|#~&".contains(character) { output.append("\\") }
            output.append(character)
        }
        return output
    }

    mutating func singleLineBlocks(_ blocks: [WordBlock]) -> String {
        var parts: [String] = []
        for block in blocks {
            switch block {
            case .pageBreak:
                break
            case .preserved(let node):
                parts.append(Self.collapseNewlines(Self.escape(node.plainText)))
            case .paragraph(let paragraph):
                parts.append(Self.collapseNewlines(marked(paragraph)))
            case .table(let nested):
                visitCells(of: nested) { parts.append($0.singleLineBlocks($1.blocks)) }
            }
        }
        return parts.filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// Calls `visit` for the cells that show their text, with what the table style gives to it.
    private mutating func visitCells(of table: WordTable, _ visit: (inout WordMarkdown, WordTableCell) -> Void) {
        let (outer, conditions) = (context.tableStyle, context.conditions(of: table))
        for (rowIndex, row) in table.rows.enumerated() {
            for (index, cell) in row.cells.enumerated() where cell.verticalMerge != .continue {
                context.tableStyle = conditions?[rowIndex][index].text ?? []
                visit(&self, cell)
            }
        }
        context.tableStyle = outer
    }

    private static func collapseNewlines(_ text: String) -> String {
        text
            .replacingOccurrences(of: "\\\r\n", with: " ")
            .replacingOccurrences(of: "\\\n", with: " ")
            .replacingOccurrences(of: "\\\r", with: " ")
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
    }

    private static func safeImageTarget(_ suggested: String?) -> String {
        let trimmed = (suggested ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !LinkSafety.isUnsafe(trimmed),
              LinkSafety.scheme(of: trimmed) == nil || LinkSafety.exportAddress(trimmed) != nil else {
            return "image"
        }
        return trimmed
    }

    static func encodeURLTarget(_ raw: String) -> String {
        var out = ""
        out.reserveCapacity(raw.count)
        for scalar in raw.unicodeScalars {
            let v = scalar.value
            let mustEncode = v <= 0x20 || v == 0x7F
                || scalar == "(" || scalar == ")"
                || scalar == "<" || scalar == ">"
                || scalar == "\"" || scalar == "\\"
            if mustEncode {
                for byte in String(scalar).utf8 {
                    out += String(format: "%%%02X", byte)
                }
            } else {
                out.unicodeScalars.append(scalar)
            }
        }
        return out
    }

    private mutating func cellText(_ cell: WordTableCell) -> String {
        var parts: [String] = []
        for block in cell.blocks {
            switch block {
            case .paragraph(let paragraph):
                parts.append(marked(paragraph))
            case .table:
                parts.append(singleLineBlocks([block]))
            case .preserved(let node) where !node.plainText.isEmpty:
                parts.append(Self.escape(node.plainText))
            case .preserved, .pageBreak:
                break
            }
        }
        return Self.collapseNewlines(parts.joined(separator: "<br>").replacingOccurrences(of: "\\\n", with: "<br>"))
    }

    private mutating func table(_ table: WordTable) -> String {
        var texts: [String] = []
        visitCells(of: table) { texts.append($0.cellText($1)) }
        var rest = texts[...]
        let columns = max(table.columnCount, 1)
        var lines: [String] = []
        for (index, row) in table.rows.enumerated() {
            let grid = row.grid
            var text = grid.text(in: row, separator: " | ") { _, _ in rest.removeFirst() }
            text += String(repeating: " | ", count: max(columns - max(1, grid.columnCount), 0))
            lines.append("| " + text + " |")
            if index == 0 { lines.append("|" + String(repeating: " --- |", count: columns)) }
        }
        return lines.joined(separator: "\n")
    }
}

extension WordRowGrid {
    /// Keep skipped and covered columns empty, without allocating a string array for a wide span.
    func text(in row: WordTableRow, separator: String, content: (Int, WordTableCell) -> String) -> String {
        var result = ""
        var cursor = 0
        for (index, cell) in row.cells.enumerated() where cell.verticalMerge != .continue {
            let column = columns[index].lowerBound
            result += String(repeating: separator, count: column - cursor) + content(index, cell)
            cursor = column
        }
        return result + String(repeating: separator, count: max(0, columnCount - cursor - 1))
    }
}
