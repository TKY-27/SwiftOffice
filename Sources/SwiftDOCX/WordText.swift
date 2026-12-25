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

        var count = 0, bodyMatches = 0
        var updatedSections = sections
        for idx in updatedSections.indices {
            updatedSections[idx].blocks = updatedSections[idx].blocks.map {
                $0.replacingText(using: probe, count: &bodyMatches)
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
        count += bodyMatches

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
            var substitution = WordSubstitution(replacements: probe.replacements)
            substitution.bodyMatches = bodyMatches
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
                math.text = preserved.plainText
                math.nodes = OMMLSerializer.parse(preserved.xml)
                math.preservedElement = preserved
                count += applied
            }
        } else {
            var nodeMatches = 0
            math.nodes = replaceInOMMLNodes(math.nodes, using: substitution, count: &nodeMatches)
            if nodeMatches > 0 {
                math.text = OMMLSerializer.plainText(math.nodes)
                count += nodeMatches
            } else {
                let (updated, applied) = substitution.plan.apply(to: math.text)
                if applied > 0 {
                    math.text = updated
                    math.nodes = updated.isEmpty ? [] : [.run(updated)]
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
        var parts: [String] = []
        if options.includesHeadersAndFooters {
            for sec in sections {
                for hf in [sec.firstPageHeader, sec.header, sec.evenPageHeader].compactMap({ $0 }) {
                    let text = WordPlainText.blocks(hf, options: options, numbering: numberingMap)
                    if !text.isEmpty { parts.append(text) }
                }
            }
        }
        parts.append(WordPlainText.blocks(blocks, options: options, numbering: numberingMap))
        if options.includesHeadersAndFooters {
            for sec in sections {
                for hf in [sec.firstPageFooter, sec.footer, sec.evenPageFooter].compactMap({ $0 }) {
                    let text = WordPlainText.blocks(hf, options: options, numbering: numberingMap)
                    if !text.isEmpty { parts.append(text) }
                }
            }
        }
        if options.includesFootnotesAndEndnotes {
            for note in footnotes {
                let text = WordPlainText.blocks(note.blocks, options: options, numbering: numberingMap)
                if !text.isEmpty { parts.append("[\(note.id)] \(text)") }
            }
            for note in endnotes {
                let text = WordPlainText.blocks(note.blocks, options: options, numbering: numberingMap)
                if !text.isEmpty { parts.append("[\(note.id)] \(text)") }
            }
        }
        if options.includesComments {
            for comment in comments {
                let text = WordPlainText.blocks(comment.blocks, options: options, numbering: numberingMap)
                if !text.isEmpty { parts.append("[\(comment.author)] \(text)") }
            }
        }
        return parts.joined(separator: "\n")
    }
}

enum WordPlainText {
    static func blocks(
        _ blocks: [WordBlock],
        options: PlainTextOptions = PlainTextOptions(),
        numbering: WordNumberingMap = WordNumberingMap()
    ) -> String {
        var counters = WordListCounters()
        return self.blocks(blocks, options: options, numbering: numbering, counters: &counters)
    }

    private static func blocks(
        _ blocks: [WordBlock],
        options: PlainTextOptions,
        numbering: WordNumberingMap,
        counters: inout WordListCounters
    ) -> String {
        blocks.map { block in
            switch block {
            case .paragraph(let paragraph):
                let body = inlines(paragraph.content, options: options)
                if options.includesListMarkers, let list = paragraph.list {
                    let marker = WordNumberingFormatter.formatMarker(
                        for: list,
                        numbering: numbering,
                        counters: &counters
                    ).marker
                    return marker.isEmpty ? body : "\(marker) \(body)"
                } else {
                    counters.endAnonymousLists()
                    return body
                }
            case .pageBreak:
                counters.endAnonymousLists()
                return ""
            case .preserved(let node):
                counters.endAnonymousLists()
                return node.plainText
            case .table(let table):
                counters.endAnonymousLists()
                return table.rows.map { row in
                    row.cells.map { cell in
                        Self.blocks(cell.blocks, options: options, numbering: numbering, counters: &counters)
                            .replacingOccurrences(of: "\n", with: " ")
                    }.joined(separator: "\t")
                }.joined(separator: "\n")
            }
        }.joined(separator: "\n")
    }

    static func inlines(_ content: [WordInline], options: PlainTextOptions) -> String {
        content.reduce(into: "") { result, inline in
            switch inline {
            case .text(let run) where run.format.isHidden == true:
                break
            case .text(let run):
                result += run.shownText
            case .tab:
                result += "\t"
            case .lineBreak, .pageBreak, .columnBreak:
                result += "\n"
            case .field(let field) where field.format.isHidden == true:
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
        let (footnotes, endnotes) = (document.footnotes, document.endnotes)
        var md = WordMarkdown.blocks(document.blocks, numbering: numberingMap)
        if !footnotes.isEmpty {
            let notesMD = footnotes.map { note in
                "[^\(note.id)]: \(WordMarkdown.singleLineBlocks(note.blocks))"
            }.joined(separator: "\n")
            if !notesMD.isEmpty {
                md += (md.isEmpty ? "" : "\n\n") + notesMD
            }
        }
        if !endnotes.isEmpty {
            let notesMD = endnotes.map { note in
                "[^en\(note.id)]: \(WordMarkdown.singleLineBlocks(note.blocks))"
            }.joined(separator: "\n")
            if !notesMD.isEmpty {
                md += (md.isEmpty ? "" : "\n\n") + notesMD
            }
        }
        return md
    }
}

enum WordMarkdown {
    static func blocks(_ blocks: [WordBlock], numbering: WordNumberingMap = WordNumberingMap()) -> String {
        var output = ""
        var previousWasList = false
        var listCounters = WordListCounters()

        for block in blocks {
            if case .preserved(let node) = block, node.plainText.isEmpty {
                continue
            }
            let (text, isList) = markdown(block, numbering: numbering, counters: &listCounters)
            if !isList { listCounters.endAnonymousLists() }
            if !output.isEmpty { output += previousWasList && isList ? "\n" : "\n\n" }
            output += text
            previousWasList = isList
        }
        return output
    }

    private static func markdown(
        _ block: WordBlock,
        numbering: WordNumberingMap,
        counters: inout WordListCounters
    ) -> (String, isList: Bool) {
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
                let level = min(max(list.level, 0), 8)
                let indent = String(repeating: "   ", count: level)
                if list.kind == .bullet {
                    return (indent + "- " + text, true)
                }
                let number = counters.advance(list, level: level, numbering: numbering)[level] ?? 1
                return (indent + "\(number). " + text, true)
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
            case .text(let run) where run.format.isHidden == true:
                break
            case .text(let run):
                output += self.run(run)
            case .tab:
                output += " "
            case .lineBreak, .pageBreak, .columnBreak:
                output += "\\\n"
            case .image(let image):
                let alt = collapseNewlines(escape(image.altText ?? ""))
                let target = encodeURLTarget(safeImageTarget(image.image.suggestedFileName))
                output += "![\(alt)](\(target))"
            case .field(let field):
                output += escape(field.cachedResult ?? field.evaluatedText())
            case .ruby(let ruby):
                if ruby.phonetic.isEmpty {
                    output += escape(ruby.base)
                } else {
                    output += "<ruby>\(escape(ruby.base))<rt>\(escape(ruby.phonetic))</rt></ruby>"
                }
            case .footnoteReference(let reference):
                output += "[^\(reference.id)]"
            case .endnoteReference(let reference):
                output += "[^en\(reference.id)]"
            case .commentReference:
                break
            case .revision(let rev):
                if rev.type == .insertion {
                    output += inlines(rev.content)
                }
            case .shape(let shape):
                let shapeText = singleLineBlocks(shape.textBlocks)
                if !shapeText.isEmpty { output += shapeText }
            case .chart(let wordChart):
                let label = collapseNewlines(escape(wordChart.chart.title ?? wordChart.altText ?? "Chart"))
                output += "*[\(label)]*"
            case .math(let math):
                let tex = math.latex()
                output += math.isDisplay ? "$$\(tex)$$" : "$\(tex)$"
            case .preserved(let node):
                if !node.plainText.isEmpty { output += escape(node.plainText) }
            }
        }
        return output
    }

    private static func run(_ run: WordRun) -> String {
        let shown = run.shownText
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

    static func singleLineBlocks(_ blocks: [WordBlock]) -> String {
        blocks.compactMap { block -> String? in
            switch block {
            case .pageBreak:
                return nil
            case .preserved(let node):
                let text = collapseNewlines(escape(node.plainText))
                return text.isEmpty ? nil : text
            case .paragraph(let paragraph):
                let text = collapseNewlines(inlines(paragraph.content))
                return text.isEmpty ? nil : text
            case .table(let nested):
                let rows = nested.rows.compactMap { row -> String? in
                    let cells = row.cells.compactMap { cell -> String? in
                        guard cell.verticalMerge != .continue else { return nil }
                        let value = singleLineBlocks(cell.blocks)
                        return value.isEmpty ? nil : value
                    }
                    return cells.isEmpty ? nil : cells.joined(separator: " ")
                }
                return rows.isEmpty ? nil : rows.joined(separator: " ")
            }
        }.joined(separator: " ")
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

    private static func table(_ table: WordTable) -> String {
        let columns = max(table.columnCount, 1)
        var lines: [String] = []
        for (index, row) in table.rows.enumerated() {
            var cells: [String] = []
            for cell in row.cells {
                let text = cell.verticalMerge == .continue ? "" : cell.blocks.compactMap { block -> String? in
                    switch block {
                    case .paragraph(let paragraph):
                        return inlines(paragraph.content)
                    case .table(let nested):
                        return singleLineBlocks([.table(nested)])
                    case .preserved(let node) where !node.plainText.isEmpty:
                        return escape(node.plainText)
                    default:
                        return nil
                    }
                }.joined(separator: "<br>")
                    .replacingOccurrences(of: "\\\n", with: "<br>")
                cells.append(collapseNewlines(text))
                cells += Array(repeating: "", count: cell.columnSpan - 1)
            }
            cells += Array(repeating: "", count: max(columns - cells.count, 0))
            lines.append("| " + cells.joined(separator: " | ") + " |")
            if index == 0 { lines.append("|" + String(repeating: " --- |", count: cells.count)) }
        }
        return lines.joined(separator: "\n")
    }
}
