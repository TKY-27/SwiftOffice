import Foundation
import SwiftOfficeCore
import SwiftOfficeRender

extension Presentation {
    @discardableResult
    public mutating func replaceText(_ replacements: [String: String]) -> Int {
        let engine = CrossRunReplacementEngine(replacements)
        guard !engine.isEmpty else { return 0 }

        var total = 0
        if var title = properties.title {
            total += engine.replace(in: &title)
            properties.title = title
        }
        if var subject = properties.subject {
            total += engine.replace(in: &subject)
            properties.subject = subject
        }
        for idx in slides.indices {
            total += slides[idx].applyReplacementEngine(engine)
        }
        return total
    }

    public func extractPlainText(includeNotes: Bool = false) -> String {
        slides
            .map { $0.extractPlainText(includeNotes: includeNotes) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n\n")
    }

    public func extractMarkdown(includeNotes: Bool = false) -> String {
        slides
            .enumerated()
            .map { idx, slide in
                slide.renderMarkdown(slideNumber: idx + 1, includeNotes: includeNotes)
            }
            .joined(separator: "\n\n")
    }
}

extension Slide {
    @discardableResult
    public mutating func replaceText(_ replacements: [String: String]) -> Int {
        let engine = CrossRunReplacementEngine(replacements)
        guard !engine.isEmpty else { return 0 }
        return applyReplacementEngine(engine)
    }

    public func extractPlainText(includeNotes: Bool = false) -> String {
        var blocks: [String] = []

        let resolvedTitle = effectiveTitleText
        if let resolvedTitle, !resolvedTitle.isEmpty {
            blocks.append(resolvedTitle)
        }

        let resolvedSubtitle = effectiveSubtitleText
        if let resolvedSubtitle, !resolvedSubtitle.isEmpty {
            blocks.append(resolvedSubtitle)
        }

        for element in elements {
            if isMirroredTitleOrSubtitleElement(element, title: resolvedTitle, subtitle: resolvedSubtitle) {
                continue
            }
            TemplateExtractor.appendPlainText(from: element, into: &blocks)
        }

        if includeNotes,
           let notesText = notes?.plainText,
           !notesText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            blocks.append(notesText)
        }

        return blocks.joined(separator: "\n")
    }

    public func extractMarkdown(includeNotes: Bool = false) -> String {
        renderMarkdown(slideNumber: nil, includeNotes: includeNotes)
    }
}

// MARK: - Cross-Run Replacement Wrapper around SwiftOfficeCore.TemplateReplacementPlan

private struct CrossRunReplacementEngine {
    struct SpanRule {
        let keyChars: [Character]
        let value: String
    }

    let corePlan: SwiftOfficeCore.TemplateReplacementPlan
    private let rulesByFirstChar: [Character: [SpanRule]]

    var isEmpty: Bool { corePlan.isEmpty }

    init(_ replacements: [String: String]) {
        self.corePlan = SwiftOfficeCore.TemplateReplacementPlan(replacements)
        if corePlan.isEmpty {
            self.rulesByFirstChar = [:]
            return
        }
        let sorted = replacements
            .filter { !$0.key.isEmpty }
            .map { (key: $0.key, chars: Array($0.key), value: $0.value) }
            .sorted { lhs, rhs in
                if lhs.chars.count != rhs.chars.count {
                    return lhs.chars.count > rhs.chars.count
                }
                return lhs.key < rhs.key
            }
        var grouped: [Character: [SpanRule]] = [:]
        for item in sorted {
            if let first = item.chars.first {
                grouped[first, default: []].append(SpanRule(keyChars: item.chars, value: item.value))
            }
        }
        self.rulesByFirstChar = grouped
    }

    func replace(in string: inout String) -> Int {
        let (updated, count) = corePlan.apply(to: string)
        if count > 0 {
            string = updated
        }
        return count
    }

    func replace(in body: inout TextBody) -> Int {
        var total = 0
        for pIdx in body.paragraphs.indices {
            total += replace(in: &body.paragraphs[pIdx])
        }
        return total
    }

    func replace(in paragraph: inout TextParagraph) -> Int {
        guard !isEmpty, !paragraph.runs.isEmpty else { return 0 }

        var newRuns: [TextRun] = []
        newRuns.reserveCapacity(paragraph.runs.count)
        var totalMatches = 0

        var idx = 0
        while idx < paragraph.runs.count {
            guard case .text = paragraph.runs[idx].content else {
                newRuns.append(paragraph.runs[idx])
                idx += 1
                continue
            }

            let segStart = idx
            var segEnd = idx + 1
            while segEnd < paragraph.runs.count {
                if case .text = paragraph.runs[segEnd].content {
                    segEnd += 1
                } else {
                    break
                }
            }

            let slice = Array(paragraph.runs[segStart..<segEnd])
            if slice.count == 1, case .text(let singleText) = slice[0].content {
                let (replaced, count) = corePlan.apply(to: singleText)
                if count > 0 {
                    newRuns.append(contentsOf: Self.splitMultilineRun(replaced, template: slice[0]))
                    totalMatches += count
                } else {
                    newRuns.append(slice[0])
                }
            } else {
                let (replacedSlice, matchCount) = replaceAcrossTextRunSlice(slice)
                newRuns.append(contentsOf: replacedSlice)
                totalMatches += matchCount
            }
            idx = segEnd
        }

        if totalMatches > 0 {
            paragraph.runs = newRuns
        }
        return totalMatches
    }

    private static func splitMultilineRun(_ raw: String, template: TextRun) -> [TextRun] {
        let normalized = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        guard normalized.contains("\n") else {
            return [TextRun(normalized, style: template.style, hyperlink: template.hyperlink)]
        }
        let lines = normalized.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var out: [TextRun] = []
        for (idx, line) in lines.enumerated() {
            if idx > 0 {
                out.append(TextRun(content: .lineBreak, style: template.style, hyperlink: template.hyperlink))
            }
            if !line.isEmpty {
                out.append(TextRun(line, style: template.style, hyperlink: template.hyperlink))
            }
        }
        return out
    }

    private func replaceAcrossTextRunSlice(_ slice: [TextRun]) -> ([TextRun], Int) {
        var combined = ""
        for run in slice {
            if case .text(let s) = run.content {
                combined += s
            }
        }
        // Fast O(N) byte-trie check via SwiftOfficeCore.TemplateReplacementPlan
        let (_, fastCount) = corePlan.apply(to: combined)
        guard fastCount > 0 else {
            return (slice, 0)
        }

        var segmentChars: [Character] = []
        var charOwnerRunOffset: [Int] = []
        segmentChars.reserveCapacity(combined.count)
        charOwnerRunOffset.reserveCapacity(combined.count)

        for (offset, run) in slice.enumerated() {
            if case .text(let s) = run.content {
                for ch in s {
                    segmentChars.append(ch)
                    charOwnerRunOffset.append(offset)
                }
            }
        }

        struct Match {
            let start: Int
            let end: Int
            let replacement: String
        }

        var matches: [Match] = []
        var cursor = 0
        let count = segmentChars.count
        while cursor < count {
            let ch = segmentChars[cursor]
            if let candidates = rulesByFirstChar[ch],
               let matched = candidates.first(where: { rule in
                   let end = cursor + rule.keyChars.count
                   guard end <= count else { return false }
                   return segmentChars[cursor..<end].elementsEqual(rule.keyChars)
               }) {
                let end = cursor + matched.keyChars.count
                matches.append(Match(start: cursor, end: end, replacement: matched.value))
                cursor = end
            } else {
                cursor += 1
            }
        }
        guard !matches.isEmpty else { return (slice, 0) }

        enum Piece {
            case text(ownerOffset: Int, text: String)
            case lineBreak(ownerOffset: Int)
        }
        var pieces: [Piece] = []

        func appendText(_ str: String, owner: Int) {
            guard !str.isEmpty else { return }
            if case .text(let lastOwner, let existing)? = pieces.last, lastOwner == owner {
                pieces[pieces.count - 1] = .text(ownerOffset: owner, text: existing + str)
            } else {
                pieces.append(.text(ownerOffset: owner, text: str))
            }
        }

        func appendReplacement(_ raw: String, owner: Int) {
            guard !raw.isEmpty else { return }
            let normalized = raw
                .replacingOccurrences(of: "\r\n", with: "\n")
                .replacingOccurrences(of: "\r", with: "\n")
            if !normalized.contains("\n") {
                appendText(normalized, owner: owner)
                return
            }
            let lines = normalized.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            for (lineIdx, line) in lines.enumerated() {
                if lineIdx > 0 {
                    pieces.append(.lineBreak(ownerOffset: owner))
                }
                appendText(line, owner: owner)
            }
        }

        func appendUnmatchedRange(_ range: Range<Int>) {
            var pos = range.lowerBound
            while pos < range.upperBound {
                let owner = charOwnerRunOffset[pos]
                var runEnd = pos + 1
                while runEnd < range.upperBound && charOwnerRunOffset[runEnd] == owner {
                    runEnd += 1
                }
                appendText(String(segmentChars[pos..<runEnd]), owner: owner)
                pos = runEnd
            }
        }

        var pos = 0
        for match in matches {
            if pos < match.start {
                appendUnmatchedRange(pos..<match.start)
            }
            let firstOwner = charOwnerRunOffset[match.start]
            appendReplacement(match.replacement, owner: firstOwner)
            pos = match.end
        }
        if pos < segmentChars.count {
            appendUnmatchedRange(pos..<segmentChars.count)
        }

        let builtRuns: [TextRun] = pieces.map { piece in
            switch piece {
            case .text(let owner, let text):
                let source = slice[owner]
                return TextRun(text, style: source.style, hyperlink: source.hyperlink)
            case .lineBreak(let owner):
                let source = slice[owner]
                return TextRun(content: .lineBreak, style: source.style, hyperlink: source.hyperlink)
            }
        }
        return (builtRuns, matches.count)
    }

    func replace(in element: inout SlideElement) -> Int {
        switch element {
        case .textBox(var tb):
            let count = replace(in: &tb.text)
            if count > 0 { element = .textBox(tb) }
            return count

        case .shape(var sh):
            guard var body = sh.text else { return 0 }
            let count = replace(in: &body)
            if count > 0 {
                sh.text = body
                element = .shape(sh)
            }
            return count

        case .table(var tblEl):
            var count = 0
            for r in tblEl.table.rows.indices {
                for c in tblEl.table.rows[r].cells.indices {
                    count += replace(in: &tblEl.table.rows[r].cells[c].text)
                }
            }
            if count > 0 { element = .table(tblEl) }
            return count

        case .chart(var chEl):
            var count = 0
            if var chartTitle = chEl.chart.title {
                let c = replace(in: &chartTitle)
                if c > 0 {
                    chEl.chart.title = chartTitle
                    count += c
                }
            }
            for cIdx in chEl.chart.categories.indices {
                count += replace(in: &chEl.chart.categories[cIdx])
            }
            for sIdx in chEl.chart.series.indices {
                count += replace(in: &chEl.chart.series[sIdx].name)
            }
            if count > 0 { element = .chart(chEl) }
            return count

        case .group(var grp):
            var count = 0
            for idx in grp.elements.indices {
                count += replace(in: &grp.elements[idx])
            }
            if count > 0 { element = .group(grp) }
            return count

        case .picture, .connector, .preserved:
            return 0
        }
    }
}

// MARK: - Slide Replacement & Extraction Helpers

extension Slide {
    fileprivate mutating func applyReplacementEngine(_ engine: CrossRunReplacementEngine) -> Int {
        let preTitlePlaceholderText = firstPlaceholderPlainText(types: ["title", "ctrTitle"])
        let preSubtitlePlaceholderText = firstPlaceholderPlainText(types: ["subTitle"])

        var total = 0
        for idx in elements.indices {
            total += engine.replace(in: &elements[idx])
        }

        let postTitlePlaceholderText = firstPlaceholderPlainText(types: ["title", "ctrTitle"])
        if let preTitle = preTitlePlaceholderText,
           let postTitle = postTitlePlaceholderText,
           title == preTitle {
            title = postTitle
        } else if var currentTitle = title {
            total += engine.replace(in: &currentTitle)
            title = currentTitle
        }

        let postSubtitlePlaceholderText = firstPlaceholderPlainText(types: ["subTitle"])
        if let preSub = preSubtitlePlaceholderText,
           let postSub = postSubtitlePlaceholderText,
           subtitle == preSub {
            subtitle = postSub
        } else if var currentSub = subtitle {
            total += engine.replace(in: &currentSub)
            subtitle = currentSub
        }

        if var currentNotes = notes {
            let c = engine.replace(in: &currentNotes.body)
            if c > 0 {
                notes = currentNotes
                total += c
            }
        }

        for cIdx in comments.indices {
            total += engine.replace(in: &comments[cIdx].text)
        }

        return total
    }

    fileprivate var effectiveTitleText: String? {
        if let title, !title.isEmpty {
            return title
        }
        if let phTitle = firstPlaceholderPlainText(types: ["title", "ctrTitle"]), !phTitle.isEmpty {
            return phTitle
        }
        return nil
    }

    fileprivate var effectiveSubtitleText: String? {
        if let subtitle, !subtitle.isEmpty {
            return subtitle
        }
        if let phSub = firstPlaceholderPlainText(types: ["subTitle"]), !phSub.isEmpty {
            return phSub
        }
        return nil
    }

    private func firstPlaceholderPlainText(types: Set<String>) -> String? {
        for element in elements {
            switch element {
            case .textBox(let tb):
                if let t = tb.placeholder?.type, types.contains(t) {
                    return tb.text.plainText
                }
            case .shape(let sh):
                if let t = sh.placeholder?.type, types.contains(t) {
                    return sh.text?.plainText
                }
            default:
                break
            }
        }
        return nil
    }

    fileprivate func isMirroredTitleOrSubtitleElement(
        _ element: SlideElement,
        title: String?,
        subtitle: String?
    ) -> Bool {
        let phType: String?
        let plain: String?
        switch element {
        case .textBox(let tb):
            phType = tb.placeholder?.type
            plain = tb.text.plainText
        case .shape(let sh):
            phType = sh.placeholder?.type
            plain = sh.text?.plainText
        default:
            return false
        }
        guard let phType else { return false }
        let isTitlePh = phType == "title" || phType == "ctrTitle"
        if isTitlePh, let title, plain == title {
            return true
        }
        if phType == "subTitle", let subtitle, plain == subtitle {
            return true
        }
        return false
    }

    fileprivate func renderMarkdown(slideNumber: Int?, includeNotes: Bool) -> String {
        var sections: [String] = []

        let resolvedTitle = effectiveTitleText?
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespaces)
        if let slideNumber {
            if let resolvedTitle, !resolvedTitle.isEmpty {
                sections.append("## Slide \(slideNumber): \(resolvedTitle)")
            } else {
                sections.append("## Slide \(slideNumber)")
            }
        } else if let resolvedTitle, !resolvedTitle.isEmpty {
            sections.append("## \(resolvedTitle)")
        }

        let resolvedSubtitle = effectiveSubtitleText?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let resolvedSubtitle, !resolvedSubtitle.isEmpty {
            sections.append("*\(resolvedSubtitle)*")
        }

        for element in elements {
            if isMirroredTitleOrSubtitleElement(element, title: effectiveTitleText, subtitle: effectiveSubtitleText) {
                continue
            }
            if let rendered = TemplateExtractor.renderMarkdown(for: element), !rendered.isEmpty {
                sections.append(rendered)
            }
        }

        if includeNotes,
           let notesText = notes?.plainText.trimmingCharacters(in: .whitespacesAndNewlines),
           !notesText.isEmpty {
            let lines = notesText.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            var quoteLines: [String] = []
            for (idx, line) in lines.enumerated() {
                if idx == 0 {
                    quoteLines.append("> **Notes:** \(line)")
                } else {
                    quoteLines.append(line.isEmpty ? ">" : "> \(line)")
                }
            }
            sections.append(quoteLines.joined(separator: "\n"))
        }

        return sections.joined(separator: "\n\n")
    }
}

// MARK: - PlainText & GFM Markdown Formatters

private enum TemplateExtractor {
    static func appendPlainText(from element: SlideElement, into blocks: inout [String]) {
        switch element {
        case .textBox(let tb):
            let text = tb.text.plainText
            if !text.isEmpty { blocks.append(text) }

        case .shape(let sh):
            if let text = sh.text?.plainText, !text.isEmpty {
                blocks.append(text)
            }

        case .table(let tblEl):
            let rows = tblEl.table.rows.map { row in
                row.cells.map { $0.text.plainText.replacingOccurrences(of: "\n", with: " ") }.joined(separator: "\t")
            }
            let joined = rows.joined(separator: "\n")
            if !joined.isEmpty { blocks.append(joined) }

        case .chart(let chEl):
            var lines: [String] = []
            if let title = chEl.chart.title, !title.isEmpty {
                lines.append(title)
            }
            for ser in chEl.chart.series {
                let pairs = ser.values.enumerated().map { idx, val -> String in
                    let formatted = formatNumber(val)
                    if idx < chEl.chart.categories.count {
                        return "\(chEl.chart.categories[idx]): \(formatted)"
                    }
                    return formatted
                }
                let prefix = ser.name.isEmpty ? "" : "\(ser.name): "
                lines.append(prefix + pairs.joined(separator: ", "))
            }
            if !lines.isEmpty { blocks.append(lines.joined(separator: "\n")) }

        case .group(let grp):
            for child in grp.elements {
                appendPlainText(from: child, into: &blocks)
            }

        case .picture, .connector, .preserved:
            break
        }
    }

    static func renderMarkdown(for element: SlideElement) -> String? {
        switch element {
        case .textBox(let tb):
            let isBodyPh = tb.placeholder?.type == "body" || tb.placeholder?.type == "obj"
            return renderTextBodyMarkdown(tb.text, defaultBulleted: isBodyPh)

        case .shape(let sh):
            guard let body = sh.text else { return nil }
            let isBodyPh = sh.placeholder?.type == "body" || sh.placeholder?.type == "obj"
            return renderTextBodyMarkdown(body, defaultBulleted: isBodyPh)

        case .picture(let pic):
            let alt = pic.isDecorative ? "" : (pic.altText ?? pic.name ?? "image")
            let file = pic.image.suggestedFileName ?? "image.\((pic.image.formatHint ?? .png).fileExtension)"
            let safeAlt = alt
                .replacingOccurrences(of: "\n", with: " ")
                .replacingOccurrences(of: "[", with: "\\[")
                .replacingOccurrences(of: "]", with: "\\]")
            return "![\(safeAlt)](\(file))"

        case .table(let tblEl):
            return renderTableMarkdown(tblEl.table)

        case .chart(let chEl):
            return renderChartMarkdown(chEl.chart)

        case .group(let grp):
            let parts = grp.elements.compactMap(renderMarkdown(for:)).filter { !$0.isEmpty }
            return parts.isEmpty ? nil : parts.joined(separator: "\n\n")

        case .connector, .preserved:
            return nil
        }
    }

    private static func renderTextBodyMarkdown(_ body: TextBody, defaultBulleted: Bool) -> String? {
        var lines: [String] = []
        var numberedCounters: [Int: Int] = [:]

        for para in body.paragraphs {
            let renderedRuns = para.runs.map(renderRunMarkdown).joined()
            let trimmed = renderedRuns.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                continue
            }

            let level = para.style.indentLevel
            let indent = String(repeating: "  ", count: level)

            switch para.style.bullet {
            case .character:
                numberedCounters[level] = nil
                lines.append(formatMultilineListItem(trimmed, prefix: "\(indent)- ", continuationIndent: "\(indent)  "))
            case .numbered(_, let startAt):
                let current = numberedCounters[level] ?? startAt
                numberedCounters[level] = current + 1
                let prefix = "\(indent)\(current). "
                let cont = String(repeating: " ", count: prefix.count)
                lines.append(formatMultilineListItem(trimmed, prefix: prefix, continuationIndent: cont))
            case .inherited:
                numberedCounters[level] = nil
                if defaultBulleted || level > 0 {
                    lines.append(formatMultilineListItem(
                        trimmed,
                        prefix: "\(indent)- ",
                        continuationIndent: "\(indent)  "
                    ))
                } else {
                    lines.append(trimmed)
                }
            case .none:
                numberedCounters[level] = nil
                lines.append(trimmed)
            }
        }

        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    private static func formatMultilineListItem(_ text: String, prefix: String, continuationIndent: String) -> String {
        let parts = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        guard parts.count > 1 else {
            return prefix + text
        }
        return parts.enumerated().map { idx, line in
            idx == 0 ? (prefix + line) : (continuationIndent + line)
        }.joined(separator: "\n")
    }

    private static func renderRunMarkdown(_ run: TextRun) -> String {
        let raw: String
        switch run.content {
        case .text(let s):
            raw = s
        case .lineBreak:
            return "\n"
        case .field(_, _, let display):
            raw = display
        }

        guard !raw.isEmpty else { return "" }

        var formatted = raw
        let isBold = run.style.isBold == true
        let isItalic = run.style.isItalic == true
        let isStrike = run.style.isStrikethrough == true

        if !formatted.trimmingCharacters(in: .whitespaces).isEmpty {
            if isBold && isItalic {
                formatted = "***\(formatted)***"
            } else if isBold {
                formatted = "**\(formatted)**"
            } else if isItalic {
                formatted = "*\(formatted)*"
            }
            if isStrike {
                formatted = "~~\(formatted)~~"
            }
        }

        if let link = run.hyperlink {
            switch link {
            case .url(let url, _):
                formatted = "[\(formatted)](\(url))"
            case .slide(let id, _):
                formatted = "[\(formatted)](#\(id.rawValue))"
            case .nextSlide, .previousSlide, .firstSlide, .lastSlide:
                break
            }
        }

        return formatted
    }

    private static func renderTableMarkdown(_ table: SlideTable) -> String? {
        guard !table.rows.isEmpty else { return nil }
        let grid = ResolvedTableGrid(table: table)
        let colCount = grid.colCount
        guard colCount > 0 else { return nil }

        var gfmRows: [[String]] = []
        for r in 0..<grid.rowCount {
            var rowCells: [String] = []
            for c in 0..<colCount {
                switch grid.slots[r][c] {
                case .origin(let cell, _, _):
                    rowCells.append(escapePipeCell(cell.text.plainText))
                case .empty, .continuation:
                    rowCells.append("")
                }
            }
            gfmRows.append(rowCells)
        }

        var lines: [String] = []
        let header = gfmRows[0]
        lines.append("| " + header.joined(separator: " | ") + " |")
        lines.append("| " + Array(repeating: "---", count: colCount).joined(separator: " | ") + " |")
        for dataRow in gfmRows.dropFirst() {
            lines.append("| " + dataRow.joined(separator: " | ") + " |")
        }
        return lines.joined(separator: "\n")
    }

    private static func renderChartMarkdown(_ chart: SlideChart) -> String {
        var lines: [String] = []
        if let title = chart.title, !title.isEmpty {
            lines.append("**Chart: \(title)**")
        } else {
            lines.append("**Chart (\(chart.kind.rawValue))**")
        }

        guard !chart.series.isEmpty else {
            return lines.joined(separator: "\n\n")
        }

        let rowCount = max(chart.categories.count, chart.series.map(\.values.count).max() ?? 0)
        guard rowCount > 0 else {
            return lines.joined(separator: "\n\n")
        }

        var header = ["Category"]
        for (sIdx, ser) in chart.series.enumerated() {
            let name = ser.name.isEmpty ? "Series \(sIdx + 1)" : escapePipeCell(ser.name)
            header.append(name)
        }

        var tableLines: [String] = []
        tableLines.append("| " + header.joined(separator: " | ") + " |")
        tableLines.append("| " + Array(repeating: "---", count: header.count).joined(separator: " | ") + " |")

        for rIdx in 0..<rowCount {
            let cat = rIdx < chart.categories.count ? escapePipeCell(chart.categories[rIdx]) : "\(rIdx + 1)"
            var row = [cat]
            for ser in chart.series {
                let val = rIdx < ser.values.count ? formatNumber(ser.values[rIdx]) : ""
                row.append(val)
            }
            tableLines.append("| " + row.joined(separator: " | ") + " |")
        }

        lines.append(tableLines.joined(separator: "\n"))
        return lines.joined(separator: "\n\n")
    }

    private static func escapePipeCell(_ raw: String) -> String {
        raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "|", with: "\\|")
            .replacingOccurrences(of: "\n", with: "<br>")
            .trimmingCharacters(in: .whitespaces)
    }

    private static func formatNumber(_ value: Double) -> String {
        guard value.isFinite else { return "0" }
        if value.rounded() == value && abs(value) < 1e15 {
            return String(Int64(value))
        }
        return String(format: "%.4g", value)
    }
}

extension Presentation {
    @discardableResult
    public mutating func replaceText(_ target: String, with replacement: String) -> Int {
        guard !target.isEmpty else { return 0 }
        return replaceText([target: replacement])
    }
}

extension Slide {
    @discardableResult
    public mutating func replaceText(_ target: String, with replacement: String) -> Int {
        guard !target.isEmpty else { return 0 }
        return replaceText([target: replacement])
    }
}
