import Foundation
import SwiftOfficeCore
import SwiftOfficeRender
#if canImport(CoreText)
import CoreText
#endif

extension WordDocument: PaginatedDocument {
    /// Paginate the document using its paper size and margins. Page breaks, headers,
    /// footers and table headings participate in layout. No external resources are loaded.
    public func renderedPages() throws -> [OfficePage] {
        let setup = pageSetup
        let m = setup.margins
        guard [setup.width, setup.height, m.left, m.right, m.top, m.bottom, m.header, m.footer]
            .allSatisfy({ $0.isFinite && $0 >= 0 }), setup.textWidth >= 1, setup.height > m.top + m.bottom else {
            throw OfficeExportError.invalidPageSize
        }

        func marginContent(_ blocks: [WordBlock]?) throws -> WordColumn {
            var flow = WordFlow(width: setup.textWidth, height: setup.height)
            try flow.compose(blocks ?? [])
            guard flow.completed.isEmpty else { throw OfficeExportError.invalidPageSize }
            return flow.current
        }
        let top = try marginContent(header)
        let bottom = try marginContent(footer)
        let start = top.height > 0 ? max(m.top, m.header + top.height) : m.top
        let end = setup.height - (bottom.height > 0 ? max(m.bottom, m.footer + bottom.height) : m.bottom)
        guard end - start >= 1 else { throw OfficeExportError.invalidPageSize }
        var flow = WordFlow(width: setup.textWidth, height: end - start)
        try flow.compose(blocks)
        let size = SlideSize.pt(width: setup.width, height: setup.height)
        let headerElements = top.translated(x: m.left, y: m.header)
        let footerElements = bottom.translated(x: m.left, y: setup.height - m.footer - bottom.height)
        var remaining = SecurityLimits.standard.maxXMLNodeCount
        return try (flow.completed + [flow.current]).map { page in
            remaining -= headerElements.count + page.elements.count + footerElements.count
            guard remaining >= 0 else { throw OfficeExportError.sceneTooComplex }
            return OfficePage(size: size, elements: headerElements + page.translated(x: m.left, y: start) + footerElements)
        }
    }
}

private struct WordColumn {
    var elements: [SlideElement] = []
    var height = 0.0

    func translated(x: Double, y: Double) -> [SlideElement] {
        elements.map { element in
            guard var frame = element.frame else { return element }
            var result = element
            frame.x += .pt(x)
            frame.y += .pt(y)
            result.frame = frame
            return result
        }
    }
}

/// Coordinates are local to a body, header, footer or table cell.
private struct WordFlow {
    let width: Double
    let height: Double
    var depth = 0
    var completed: [WordColumn] = []
    var completedElementCount = 0
    var current = WordColumn()
    var spacing = 0.0
    var counters: [Int: [Int: Int]] = [:]

    mutating func compose(_ blocks: [WordBlock]) throws {
        guard depth < SecurityLimits.standard.maxXMLDepth else { throw OfficeExportError.sceneTooComplex }
        for block in blocks {
            switch block {
            case .pageBreak: try nextPage()
            case .paragraph(let paragraph): try compose(paragraph)
            case .table(let table): try compose(table)
            }
        }
    }

    mutating func nextPage() throws {
        guard completed.count + 1 < SecurityLimits.standard.maxSlideCount else {
            throw OfficeExportError.sceneTooComplex
        }
        completedElementCount += current.elements.count
        completed.append(current)
        current = WordColumn()
        spacing = 0
    }

    mutating func place(_ column: WordColumn) throws {
        if current.height > 0, current.height + spacing + column.height > height { try nextPage() }
        current.elements += column.translated(x: 0, y: current.height + spacing)
        current.height += column.height + spacing
        spacing = 0
        guard current.elements.count + completedElementCount <= SecurityLimits.standard.maxXMLNodeCount else {
            throw OfficeExportError.sceneTooComplex
        }
    }

    mutating func marker(for list: WordListItem?) -> String? {
        guard let list else {
            counters[0] = nil
            return nil
        }
        guard list.kind == .numbered else { return "•" }
        let key = list.numberingID ?? 0
        let level = min(8, max(0, list.level))
        var levels = (counters[key] ?? [:]).filter { $0.key <= level }
        levels[level, default: 0] += 1
        counters[key] = levels
        return "\(levels[level] ?? 1)."
    }

    mutating func compose(_ paragraph: WordParagraph) throws {
        let defaultStyle = paragraph.renderStyle
        let pointSize = defaultStyle.fontSize ?? 11
        let lineSpacing = min(10, max(0.5, paragraph.lineSpacing ?? 1.08))
        let marker = marker(for: paragraph.list)
        let listIndent = paragraph.list.map { 18.0 * Double(1 + min(8, max(0, $0.level))) } ?? 0
        let indent = min(width - 1, max(0, paragraph.indentLeft ?? listIndent))
        let first = min(width - 1, max(0, indent + (marker == nil ? (paragraph.firstLineIndent ?? 0) : 0)))
        let isHeading = defaultStyle.isBold == true
        if current.height > 0 {
            spacing = max(spacing, paragraph.spacingBefore ?? (isHeading ? 12 : 0))
            if isHeading && current.height + spacing + pointSize * 1.3 + 18 > height { try nextPage() }
        }

        var line = WordLine(left: first)
        var firstLine = true
        func finish(_ flow: inout WordFlow, justified: Bool = false) throws {
            let column = line.column(
                width: flow.width, maxHeight: flow.height, alignment: paragraph.alignment, justify: justified,
                style: defaultStyle, lineSpacing: lineSpacing, marker: firstLine ? marker : nil
            )
            try flow.place(column)
            line = WordLine(left: indent)
            firstLine = false
        }
        var runs: [TextRun] = []
        func flush(_ flow: inout WordFlow) throws {
            guard !runs.isEmpty else { return }
            var text = WordTypesetter(runs)
            while !text.finished {
                let space = flow.width - line.left - line.advance
                if space < 1 && !line.elements.isEmpty { try finish(&flow); continue }
                let piece = text.take(width: max(1, space))
                let natural = min(flow.height, max(piece.height, 1))
                let frame = SlideFrame.pt(x: line.advance, y: 0, width: piece.width, height: natural)
                var body = TextBody(paragraphs: [TextParagraph(runs: piece.runs)], insets: .zero, wrapsText: false)
                if piece.height > flow.height { body.autofit = .shrinkText() }
                line.append(.textBox(TextBox(body, frame: frame)), frame: frame)
                if !text.finished { try finish(&flow, justified: true) }
            }
            runs.removeAll(keepingCapacity: true)
        }

        for inline in paragraph.content {
            switch inline {
            case .text(let run):
                let style = run.renderStyle(inheriting: defaultStyle)
                let segments = run.text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
                for (index, segment) in segments.enumerated() {
                    if index > 0 { try flush(&self); try finish(&self) }
                    if !segment.isEmpty {
                        runs.append(TextRun(String(segment), style: style, hyperlink: run.link.map { .url($0) }))
                    }
                }
            case .tab:
                runs.append(TextRun("\t", style: defaultStyle))
            case .lineBreak:
                try flush(&self)
                try finish(&self)
            case .pageBreak:
                try flush(&self)
                if !line.elements.isEmpty { try finish(&self) }
                try nextPage()
            case .image(let image):
                try flush(&self)
                guard image.width.isFinite, image.height.isFinite, image.width > 0, image.height > 0 else { continue }
                if line.advance > 0 && line.advance + image.width > width - line.left { try finish(&self) }
                let factor = min(1, (width - line.left) / image.width, height / image.height)
                let frame = SlideFrame.pt(x: line.advance, y: 0, width: image.width * factor, height: image.height * factor)
                line.append(.picture(Picture(image.asset, frame: frame, placement: .stretch, altText: image.altText)), frame: frame)
            }
        }
        try flush(&self)
        if !line.elements.isEmpty || paragraph.content.last != .pageBreak { try finish(&self) }
        let after: Double = switch paragraph.style {
        case .heading: 0
        case .title: 4
        default: depth == 0 ? 8 : 0
        }
        spacing = max(0, paragraph.spacingAfter ?? after)
    }
}

private struct WordLine {
    let left: Double
    var elements: [SlideElement] = []
    var advance = 0.0
    var height = 0.0

    mutating func append(_ element: SlideElement, frame: SlideFrame) {
        elements.append(element)
        advance += frame.width.points
        height = max(height, frame.height.points)
    }

    func column(width: Double, maxHeight: Double, alignment: WordAlignment?, justify: Bool,
                style: TextStyle, lineSpacing: Double, marker: String?) -> WordColumn {
        let textHeight = (style.fontSize ?? 11) * 1.2
        let h = min(maxHeight, max(height, textHeight * lineSpacing))
        let padding = max(0, width - left - advance)
        let offset = alignment == .center ? padding / 2 : (alignment == .right ? padding : 0)
        var result = WordColumn(height: h)
        if let marker {
            let body = TextBody(marker, style: style, alignment: .trailing, insets: .zero)
            let frame = SlideFrame.pt(x: max(0, left - 32), y: h - textHeight, width: max(1, min(left, 32) - 4), height: textHeight)
            result.elements.append(.textBox(TextBox(body, frame: frame)))
        }
        for var element in elements {
            guard var box = element.frame else { continue }
            box.x += .pt(left + offset)
            if elements.count == 1, case .textBox(var text) = element {
                box.height = .pt(h)
                if alignment == .justify, justify {
                    box.width = .pt(width - left)
                    text.text.paragraphs[0].style.alignment = .distributed
                }
                element = .textBox(text)
            } else {
                box.y = .pt(h - box.height.points)
            }
            element.frame = box
            result.elements.append(element)
        }
        return result
    }
}

private extension WordParagraph {
    var renderStyle: TextStyle {
        switch style {
        case .title: return TextStyle(fontSize: 28, isBold: true)
        case .heading(let level):
            let sizes = [16.0, 13, 12, 11, 11, 11, 11, 11, 11]
            return TextStyle(fontSize: sizes[min(max(level, 1), sizes.count) - 1], isBold: true)
        case .normal, .custom: return TextStyle(fontSize: 11)
        }
    }
}

private extension WordRun {
    func renderStyle(inheriting base: TextStyle) -> TextStyle {
        let f = format
        let size = min(1_638, max(1, f.fontSize ?? base.fontSize ?? 11))
        let offset: Double? = switch f.verticalPosition {
        case .baseline: nil
        case .superscript: 35
        case .subscript: -20
        }
        return TextStyle(
            fontSize: offset == nil ? size : size * 0.7, isBold: f.bold || base.isBold == true,
            isItalic: f.italic, isUnderlined: f.underline || link != nil, isStrikethrough: f.strikethrough,
            color: f.color.map(SlideColor.hex) ?? (link != nil ? .scheme(.hlink) : nil),
            highlight: f.highlightColor.map(SlideColor.hex), fonts: f.fontName.map(FontSet.uniform) ?? FontSet(),
            baselineOffsetPercent: offset
        )
    }
}

/// Measure the entire run sequence together so line breaks can cross formatting
/// boundaries. Break offsets are UTF-16, matching Core Text and NSString.
private struct WordTypesetter {
    private let runs: [TextRun]
    private let text: NSString
    private var offset = 0
    private var index = 0
    private var runStart = 0
    #if canImport(CoreText)
    private let typesetter: CTTypesetter
    #else
    private var characters: Substring
    #endif

    var finished: Bool { offset >= text.length }

    init(_ runs: [TextRun]) {
        self.runs = runs
        let string = runs.map(\.plainText).joined()
        text = string as NSString
        #if canImport(CoreText)
        let body = TextBody(paragraphs: [TextParagraph(runs: runs)], insets: .zero)
        let attributed = CoreTextMeasurer.buildAttributedString(for: body, defaultFontSize: 11, isVertical: false)
        typesetter = CTTypesetterCreateWithAttributedString(attributed)
        #else
        characters = string[...]
        #endif
    }

    mutating func take(width: Double) -> (runs: [TextRun], width: Double, height: Double) {
        #if canImport(CoreText)
        var length = CTTypesetterSuggestLineBreak(typesetter, offset, width)
        if length == 0 { length = text.rangeOfComposedCharacterSequence(at: offset).length }
        let line = CTTypesetterCreateLine(typesetter, CFRange(location: offset, length: length))
        var ascent: CGFloat = 0, descent: CGFloat = 0, leading: CGFloat = 0
        let advance = CTLineGetTypographicBounds(line, &ascent, &descent, &leading)
        var height = Double(ascent + descent + leading)
        #else
        var length = 0
        var advance = 0.0
        var height = 0.0
        var runIndex = index
        var end = runStart + runs[runIndex].plainText.utf16.count
        var lastSpace: (Int, Double)?
        for ch in characters {
            while offset + length >= end, runIndex + 1 < runs.count {
                runIndex += 1
                end += runs[runIndex].plainText.utf16.count
            }
            let size = runs[runIndex].style.fontSize ?? 11
            let delta = HeuristicTextMeasurer.characterWidthFactor(ch) * size
            if length > 0 && advance + delta > width {
                if let lastSpace, delta < size { (length, advance) = lastSpace }
                break
            }
            length += ch.utf16.count
            advance += delta
            if ch.isWhitespace { lastSpace = (length, advance) }
        }
        characters = characters[characters.utf16.index(characters.startIndex, offsetBy: length)...]
        #endif
        let limit = min(offset + length, text.length)
        var result: [TextRun] = []
        while index < runs.count, offset < limit {
            var run = runs[index]
            let end = runStart + run.plainText.utf16.count
            let next = min(limit, end)
            if next > offset {
                run.content = .text(text.substring(with: NSRange(location: offset, length: next - offset)))
                result.append(run)
                height = max(height, (run.style.fontSize ?? 11) * 1.2)
            }
            offset = next
            if offset == end {
                index += 1
                runStart = end
            }
        }
        return (result, min(width, max(1, advance)), height)
    }
}

private extension WordFlow {
    mutating func compose(_ table: WordTable) throws {
        let maxColumns = 256
        var count = table.columnWidths.count
        for row in table.rows {
            var columns = 0
            for cell in row.cells {
                guard cell.columnSpan > 0, cell.columnSpan <= maxColumns - columns else {
                    throw OfficeExportError.sceneTooComplex
                }
                columns += cell.columnSpan
            }
            count = max(count, columns)
        }
        guard count > 0 else { return }
        guard count <= maxColumns, height > 8 else { throw OfficeExportError.sceneTooComplex }
        let explicit = table.columnWidths
        let valid = explicit.count == count && explicit.allSatisfy { $0.isFinite && $0 > 0 }
        let total = valid ? explicit.reduce(0, +) : 0
        let factor = total > 0 ? min(1, width / total) : 1
        let widths = valid && total.isFinite ? explicit.map { $0 * factor } : Array(repeating: width / Double(count), count: count)
        var headers = WordColumn()
        var heading = true
        var activeFills: [Int: FillStyle] = [:]
        var mergeOrigins: [Int: Int] = [:]

        for row in table.rows {
            if !row.isHeader { heading = false }
            let available = height - headers.height
            guard available > 8 else { throw OfficeExportError.invalidPageSize }
            var cells: [(index: Int, x: Double, width: Double, fill: FillStyle, columns: [WordColumn])] = []
            var position = 0
            var x = 0.0
            for cell in row.cells {
                let span = widths[position..<(position + cell.columnSpan)].reduce(0, +)
                var flow = WordFlow(width: max(1, span - 8), height: available - 6, depth: depth + 1)
                if cell.verticalMerge != .continue { try flow.compose(cell.blocks) }
                let fill: FillStyle = cell.backgroundColor.map { .solid(.hex($0)) }
                    ?? (cell.verticalMerge == .continue ? activeFills[position] : nil) ?? .none
                if cell.verticalMerge == .restart { activeFills[position] = fill }
                if cell.verticalMerge == nil { activeFills[position] = nil }
                cells.append((position, x, span, fill, flow.completed + [flow.current]))
                x += span
                position += cell.columnSpan
            }

            let chunks = cells.map { $0.columns.count }.max() ?? 0
            for i in 0..<chunks {
                let tallest = cells.compactMap { $0.columns.indices.contains(i) ? $0.columns[i].height : nil }.max() ?? 0
                let rowHeight = min(available, max(17, tallest + 6))
                if current.height > 0, current.height + spacing + rowHeight > height {
                    try nextPage()
                    mergeOrigins.removeAll()
                    if headers.height > 0 { try place(headers) }
                }
                var fragment = WordColumn(height: rowHeight)
                for (cell, model) in zip(cells, row.cells) {
                    // Extend the original rectangle so a merged cell has no internal horizontal rule.
                    if model.verticalMerge == .continue, let origin = mergeOrigins[cell.index],
                       var previous = current.elements[origin].frame {
                        previous.height += .pt(rowHeight)
                        current.elements[origin].frame = previous
                        continue
                    }
                    mergeOrigins[cell.index] = model.verticalMerge == nil
                        ? nil : current.elements.count + fragment.elements.count
                    let frame = SlideFrame.pt(x: cell.x, y: 0, width: cell.width, height: rowHeight)
                    let stroke = table.hasBorders ? StrokeStyle(width: .pt(0.5), color: .black) : nil
                    fragment.elements.append(.shape(AutoShape(.rectangle, frame: frame, fill: cell.fill, stroke: stroke)))
                    if cell.columns.indices.contains(i) {
                        fragment.elements += cell.columns[i].translated(x: cell.x + 4, y: 3)
                    }
                }
                try place(fragment)
                if heading {
                    headers.elements += fragment.translated(x: 0, y: headers.height)
                    headers.height += rowHeight
                }
            }
        }
        spacing = 6
    }
}
