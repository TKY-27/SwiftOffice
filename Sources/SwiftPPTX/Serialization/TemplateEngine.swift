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

    @discardableResult
    public mutating func replaceText(_ target: String, with replacement: String) -> Int {
        guard !target.isEmpty else { return 0 }
        return replaceText([target: replacement])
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

struct CrossRunReplacementEngine {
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

    private struct SliceMatch {
        let start: Int
        let end: Int
        let replacement: String
    }

    private enum RebuiltPiece {
        case text(ownerOffset: Int, text: String)
        case lineBreak(ownerOffset: Int)
    }

    private func replaceAcrossTextRunSlice(_ slice: [TextRun]) -> ([TextRun], Int) {
        var combined = ""
        for run in slice {
            if case .text(let s) = run.content {
                combined += s
            }
        }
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

        let matches = findSliceMatches(in: segmentChars)
        guard !matches.isEmpty else { return (slice, 0) }

        let builtRuns = Self.rebuildRuns(
            from: slice,
            segmentChars: segmentChars,
            charOwnerRunOffset: charOwnerRunOffset,
            matches: matches
        )
        return (builtRuns, matches.count)
    }

    private func findSliceMatches(in segmentChars: [Character]) -> [SliceMatch] {
        var matches: [SliceMatch] = []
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
                matches.append(SliceMatch(start: cursor, end: end, replacement: matched.value))
                cursor = end
            } else {
                cursor += 1
            }
        }
        return matches
    }

    private static func rebuildRuns(
        from slice: [TextRun],
        segmentChars: [Character],
        charOwnerRunOffset: [Int],
        matches: [SliceMatch]
    ) -> [TextRun] {
        var pieces: [RebuiltPiece] = []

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
            appendReplacement(match.replacement, owner: charOwnerRunOffset[match.start])
            pos = match.end
        }
        if pos < segmentChars.count {
            appendUnmatchedRange(pos..<segmentChars.count)
        }

        return pieces.map { piece in
            switch piece {
            case .text(let owner, let text):
                let source = slice[owner]
                return TextRun(text, style: source.style, hyperlink: source.hyperlink)
            case .lineBreak(let owner):
                let source = slice[owner]
                return TextRun(content: .lineBreak, style: source.style, hyperlink: source.hyperlink)
            }
        }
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

        case .preserved(var pres):
            let xmlCount = replaceInPreservedXML(&pres.xml, countMatches: true)
            var fallbackCount = 0
            for idx in pres.fallbackElements.indices {
                fallbackCount += replace(in: &pres.fallbackElements[idx])
            }
            let total = xmlCount > 0 ? xmlCount : fallbackCount
            if total > 0 { element = .preserved(pres) }
            return total

        case .picture, .connector:
            return 0
        }
    }

    private func replaceInPreservedXML(
        _ element: inout SwiftOfficeCore.XMLElement,
        countMatches: Bool
    ) -> Int {
        let local = element.localName
        if local == "AlternateContent" {
            var total = 0
            var hasChoice = false
            for idx in element.children.indices {
                if case .element(var child) = element.children[idx] {
                    if child.localName == "Choice" {
                        total += replaceInPreservedXML(&child, countMatches: countMatches)
                        hasChoice = true
                    } else if child.localName == "Fallback" {
                        let c = replaceInPreservedXML(&child, countMatches: countMatches && !hasChoice)
                        total += c
                    } else {
                        total += replaceInPreservedXML(&child, countMatches: countMatches)
                    }
                    element.children[idx] = .element(child)
                }
            }
            return total
        }
        if local == "p" {
            return replaceInPreservedParagraph(&element, countMatches: countMatches)
        }
        if local == "t" {
            var text = element.textContent
            let count = replace(in: &text)
            if count > 0 {
                element.children = text.isEmpty ? [] : [.text(text)]
                if DrawingMLXML.needsSpacePreserve(text) {
                    element[attribute: "xml:space"] = "preserve"
                }
            }
            return countMatches ? count : 0
        }
        var total = 0
        for idx in element.children.indices {
            if case .element(var child) = element.children[idx] {
                total += replaceInPreservedXML(&child, countMatches: countMatches)
                element.children[idx] = .element(child)
            }
        }
        return total
    }

    private func replaceInPreservedParagraph(
        _ pEl: inout SwiftOfficeCore.XMLElement,
        countMatches: Bool
    ) -> Int {
        var total = 0
        var runStretchIndices: [Int] = []

        func flushStretch() {
            guard !runStretchIndices.isEmpty else { return }
            let rawStrings = runStretchIndices.map { idx -> String in
                guard case .element(let rEl) = pEl.children[idx] else { return "" }
                return rEl.firstChild(localName: "t")?.textContent ?? ""
            }
            let (updated, matchCount) = replaceAcrossRawStrings(rawStrings)
            if matchCount > 0 {
                if countMatches { total += matchCount }
                for (offset, childIdx) in runStretchIndices.enumerated() {
                    guard case .element(var rEl) = pEl.children[childIdx],
                          let tPos = rEl.children.firstIndex(where: {
                              if case .element(let el) = $0 { return el.localName == "t" }
                              return false
                          }),
                          case .element(var tEl) = rEl.children[tPos] else { continue }
                    let val = updated[offset]
                    tEl.children = val.isEmpty ? [] : [.text(val)]
                    if DrawingMLXML.needsSpacePreserve(val) {
                        tEl[attribute: "xml:space"] = "preserve"
                    }
                    rEl.children[tPos] = .element(tEl)
                    pEl.children[childIdx] = .element(rEl)
                }
            }
            runStretchIndices.removeAll(keepingCapacity: true)
        }

        for idx in pEl.children.indices {
            guard case .element(var child) = pEl.children[idx] else { continue }
            if child.localName == "r", child.firstChild(localName: "t") != nil {
                runStretchIndices.append(idx)
            } else {
                flushStretch()
                if child.localName != "rPr" && child.localName != "pPr" && child.localName != "endParaRPr" {
                    total += replaceInPreservedXML(&child, countMatches: countMatches)
                    pEl.children[idx] = .element(child)
                }
            }
        }
        flushStretch()
        return total
    }

    private func replaceAcrossRawStrings(_ strings: [String]) -> ([String], Int) {
        guard !strings.isEmpty else { return (strings, 0) }
        if strings.count == 1 {
            var single = strings[0]
            let c = replace(in: &single)
            return ([single], c)
        }
        let combined = strings.joined()
        let (_, fastCount) = corePlan.apply(to: combined)
        guard fastCount > 0 else { return (strings, 0) }

        var chars: [Character] = []
        var owner: [Int] = []
        chars.reserveCapacity(combined.count)
        owner.reserveCapacity(combined.count)
        for (sIdx, str) in strings.enumerated() {
            for ch in str {
                chars.append(ch)
                owner.append(sIdx)
            }
        }
        let matches = findSliceMatches(in: chars)
        guard !matches.isEmpty else { return (strings, 0) }

        var output = Array(repeating: "", count: strings.count)
        var pos = 0
        for m in matches {
            while pos < m.start {
                output[owner[pos]].append(chars[pos])
                pos += 1
            }
            output[owner[m.start]] += m.replacement
            pos = m.end
        }
        while pos < chars.count {
            output[owner[pos]].append(chars[pos])
            pos += 1
        }
        return (output, matches.count)
    }
}

// MARK: - Slide Replacement & Extraction Helpers

extension Slide {
    mutating func applyReplacementEngine(_ engine: CrossRunReplacementEngine) -> Int {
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

    var effectiveTitleText: String? {
        if let title, !title.isEmpty {
            return title
        }
        if let phTitle = firstPlaceholderPlainText(types: ["title", "ctrTitle"]), !phTitle.isEmpty {
            return phTitle
        }
        return nil
    }

    var effectiveSubtitleText: String? {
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

    func isMirroredTitleOrSubtitleElement(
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

    func renderMarkdown(slideNumber: Int?, includeNotes: Bool) -> String {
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
