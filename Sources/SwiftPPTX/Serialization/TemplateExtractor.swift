import Foundation
import SwiftOfficeCore
import SwiftOfficeRender

// MARK: - PlainText and GFM Markdown Formatters

enum TemplateExtractor {
    /// Without `repeatsLabels`, the text of a chart has each category once and not beside every value.
    static func appendPlainText(from element: PageElement, repeatsLabels: Bool = true, into blocks: inout [String]) {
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
            if !repeatsLabels, !chEl.chart.categories.isEmpty { lines.append(chEl.chart.categories.joined(separator: "\n")) }
            for ser in chEl.chart.series {
                let pairs = ser.values.enumerated().map { idx, val -> String in
                    let formatted = ser.blankPoints.contains(idx) ? "" : formatNumber(val)
                    if repeatsLabels, idx < chEl.chart.categories.count {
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
                appendPlainText(from: child, repeatsLabels: repeatsLabels, into: &blocks)
            }

        case .preserved(let pres):
            if !pres.undrawnText.isEmpty {
                blocks.append(pres.undrawnText.joined(separator: "\n"))
                return
            }
            let xmlText = extractPreservedXMLText(pres.xml)
            if !xmlText.isEmpty {
                blocks.append(xmlText)
            } else {
                for child in pres.fallbackElements {
                    appendPlainText(from: child, repeatsLabels: repeatsLabels, into: &blocks)
                }
            }

        case .picture, .connector:
            break
        }
    }

    static func renderMarkdown(for element: PageElement) -> String? {
        switch element {
        case .textBox(let tb):
            let isBodyPh = tb.placeholder?.kind == .body || tb.placeholder?.kind == .content
            return renderTextBodyMarkdown(tb.text, defaultBulleted: isBodyPh)

        case .shape(let sh):
            guard let body = sh.text else { return nil }
            let isBodyPh = sh.placeholder?.kind == .body || sh.placeholder?.kind == .content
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

        case .preserved(let pres):
            if !pres.undrawnText.isEmpty { return pres.undrawnText.joined(separator: "\n\n") }
            let fbParts = pres.fallbackElements.compactMap(renderMarkdown(for:)).filter { !$0.isEmpty }
            if !fbParts.isEmpty {
                return fbParts.joined(separator: "\n\n")
            }
            let text = extractPreservedXMLText(pres.xml)
            return text.isEmpty ? nil : text

        case .connector:
            return nil
        }
    }

    static func extractPreservedXMLText(_ root: SwiftOfficeCore.XMLElement) -> String {
        var paragraphs: [String] = []
        func collectParagraph(_ pEl: SwiftOfficeCore.XMLElement) -> String {
            var out = ""
            func walkP(_ el: SwiftOfficeCore.XMLElement) {
                switch el.localName {
                case "t":
                    out += el.textContent
                case "br":
                    out += "\n"
                case "rPr", "pPr", "endParaRPr":
                    break
                default:
                    for child in el.elementChildren { walkP(child) }
                }
            }
            walkP(pEl)
            return out.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        func walk(_ el: SwiftOfficeCore.XMLElement) {
            if el.localName == "AlternateContent" {
                let start = paragraphs.count
                if let choice = el.firstChild(localName: "Choice") { walk(choice) }
                if paragraphs.count == start, let fb = el.firstChild(localName: "Fallback") {
                    walk(fb)
                }
                return
            }
            if el.localName == "p" {
                let text = collectParagraph(el)
                if !text.isEmpty { paragraphs.append(text) }
                return
            }
            if el.localName == "t", el.elementChildren.isEmpty {
                let text = el.textContent.trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty { paragraphs.append(text) }
                return
            }
            for child in el.elementChildren { walk(child) }
        }
        walk(root)
        return paragraphs.joined(separator: "\n")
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

    private static func renderChartMarkdown(_ chart: OfficeChart) -> String {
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
                let val = rIdx < ser.values.count && !ser.blankPoints.contains(rIdx) ? formatNumber(ser.values[rIdx]) : ""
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
