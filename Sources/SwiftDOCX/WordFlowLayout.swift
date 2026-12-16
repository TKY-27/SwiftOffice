import Foundation
import SwiftOfficeCore
import SwiftOfficeRender

// MARK: - Column Flow, Paragraph Layout, 2D Visual Math, Ruby & Floating Drawings

struct WordFlow {
    let width: Double
    var fullPageTextWidth: Double = 0
    let height: Double
    var firstPageHeight: Double?
    var depth = 0
    var resolvedStyles = WordResolvedStyleSheet()
    var numberingMap = WordNumberingMap()
    var footnotesByID: [Int: WordNote] = [:]
    var defaultCellTextDirection: WordTextDirection?
    var fieldContext = WordFieldRenderContext()

    var completed: [WordColumn] = []
    var completedElementCount = 0
    var current = WordColumn()
    var currentFootnoteSet: Set<Int> = []
    var spacing = 0.0
    var counters: [Int: [Int: Int]] = [:]
    var recordedHeadings: [WordRecordedHeading] = []

    var activeColumnMaxHeight: Double {
        if let firstH = firstPageHeight, completed.count < max(1, fieldContext.columnsPerPage) {
            return firstH
        }
        return height
    }

    mutating func compose(_ blocks: [WordBlock]) throws {
        guard depth < SecurityLimits.standard.maxXMLDepth else { throw OfficeExportError.sceneTooComplex }
        for (idx, block) in blocks.enumerated() {
            switch block {
            case .pageBreak:
                try advanceToNextPage()
            case .preserved(let node):
                if !node.plainText.isEmpty {
                    let nextBlock = (idx + 1 < blocks.count) ? blocks[idx + 1] : nil
                    try compose(WordParagraph(node.plainText), nextBlock: nextBlock)
                }
            case .paragraph(let paragraph):
                let nextBlock = (idx + 1 < blocks.count) ? blocks[idx + 1] : nil
                try compose(paragraph, nextBlock: nextBlock)
            case .table(let table):
                try compose(table)
            }
        }
    }

    mutating func nextColumn() throws {
        let maxCols = SecurityLimits.standard.maxSlideCount * max(1, fieldContext.columnsPerPage)
        guard completed.count + 1 < maxCols else {
            throw OfficeExportError.sceneTooComplex
        }
        completedElementCount += current.elements.count + current.backgroundElements.count
        completed.append(current)
        current = WordColumn()
        currentFootnoteSet.removeAll(keepingCapacity: true)
        spacing = 0
    }

    mutating func advanceToNextPage() throws {
        let colsPerPage = max(1, fieldContext.columnsPerPage)
        repeat {
            try nextColumn()
        } while colsPerPage > 1 && (completed.count % colsPerPage != 0)
    }

    var currentPageFootnoteIDs: [Int] {
        guard depth == 0, !footnotesByID.isEmpty else { return [] }
        let colsPerPage = max(1, fieldContext.columnsPerPage)
        let pageStart = (completed.count / colsPerPage) * colsPerPage
        var ids: [Int] = []
        var seen = Set<Int>()
        if pageStart < completed.count {
            for col in completed[pageStart..<completed.count] {
                for id in col.footnoteIDs where seen.insert(id).inserted {
                    ids.append(id)
                }
            }
        }
        for id in current.footnoteIDs where seen.insert(id).inserted {
            ids.append(id)
        }
        return ids
    }

    var reservedFootnoteHeight: Double {
        footnoteHeight(for: currentPageFootnoteIDs)
    }

    func footnoteHeight(for noteIDs: [Int]) -> Double {
        guard depth == 0, !footnotesByID.isEmpty, !noteIDs.isEmpty else { return 0 }
        let noteWidth = fullPageTextWidth > 0 ? fullPageTextWidth : width
        var est = 10.0
        for id in noteIDs {
            if let note = footnotesByID[id] {
                let chars = max(20, WordPlainText.blocks(note.blocks).count)
                let lines = max(1, Int(ceil(Double(chars) / max(15.0, noteWidth / 5.5))))
                est += Double(lines) * 12.5 + 3.0
            }
        }
        return min(activeColumnMaxHeight * 0.45, est)
    }

    func effectiveColumnLimit(adding extraFootnoteIDs: [Int]) -> Double {
        var combined = currentPageFootnoteIDs
        for id in extraFootnoteIDs where !combined.contains(id) {
            combined.append(id)
        }
        return max(16, activeColumnMaxHeight - footnoteHeight(for: combined))
    }

    mutating func placeDirectly(_ column: WordColumn) throws {
        for fnID in column.footnoteIDs where currentFootnoteSet.insert(fnID).inserted {
            current.footnoteIDs.append(fnID)
        }
        let yOffset = current.height + spacing
        current.backgroundElements += column.backgroundTranslated(x: 0, y: yOffset)
        current.elements += column.translated(x: 0, y: yOffset)
        current.height += column.height + spacing
        spacing = 0
        let totalNodes = current.elements.count + current.backgroundElements.count + completedElementCount
        guard totalNodes <= SecurityLimits.standard.maxXMLNodeCount else {
            throw OfficeExportError.sceneTooComplex
        }
    }

    mutating func place(_ column: WordColumn) throws {
        let previousFootnotes = current.footnoteIDs
        let previousSet = currentFootnoteSet
        for fnID in column.footnoteIDs where currentFootnoteSet.insert(fnID).inserted {
            current.footnoteIDs.append(fnID)
        }
        let effectiveLimit = max(16, activeColumnMaxHeight - reservedFootnoteHeight)
        if current.height > 0, current.height + spacing + column.height > effectiveLimit {
            current.footnoteIDs = previousFootnotes
            currentFootnoteSet = previousSet
            try nextColumn()
            for fnID in column.footnoteIDs where currentFootnoteSet.insert(fnID).inserted {
                current.footnoteIDs.append(fnID)
            }
        }
        let yOffset = current.height + spacing
        current.backgroundElements += column.backgroundTranslated(x: 0, y: yOffset)
        current.elements += column.translated(x: 0, y: yOffset)
        current.height += column.height + spacing
        spacing = 0
        let totalNodes = current.elements.count + current.backgroundElements.count + completedElementCount
        guard totalNodes <= SecurityLimits.standard.maxXMLNodeCount else {
            throw OfficeExportError.sceneTooComplex
        }
    }

    mutating func marker(for list: WordListItem?) -> (text: String?, levelDef: WordNumberingLevel?) {
        guard let list else {
            counters[0] = nil
            return (nil, nil)
        }
        let formatted = WordNumberingFormatter.formatMarker(
            for: list,
            numbering: numberingMap,
            counters: &counters
        )
        return (formatted.marker.isEmpty ? nil : formatted.marker, formatted.levelDef)
    }

    static func appendBorderShapesStatic(
        _ borders: WordBorders,
        rect: WordBorderRect,
        into elements: inout [SlideElement]
    ) {
        func rule(_ border: WordBorder?, frame: SlideFrame) {
            guard let border, border.style != .none, border.widthPt > 0 else { return }
            let color: SlideColor = border.colorHex.map(SlideColor.hex) ?? .black
            elements.append(.shape(AutoShape(.rectangle, frame: frame, fill: .solid(color), stroke: nil)))
        }
        if let top = borders.top {
            let t = max(0.5, top.widthPt)
            rule(top, frame: .pt(x: rect.x, y: rect.y, width: rect.w, height: t))
        }
        if let bottom = borders.bottom {
            let t = max(0.5, bottom.widthPt)
            rule(bottom, frame: .pt(x: rect.x, y: max(rect.y, rect.y + rect.h - t), width: rect.w, height: t))
        }
        if let left = borders.left {
            let t = max(0.5, left.widthPt)
            rule(left, frame: .pt(x: rect.x, y: rect.y, width: t, height: rect.h))
        }
        if let right = borders.right {
            let t = max(0.5, right.widthPt)
            rule(right, frame: .pt(x: max(rect.x, rect.x + rect.w - t), y: rect.y, width: t, height: rect.h))
        }
    }
}

// MARK: - WordFlow Paragraph & Inline Composition

extension WordFlow {
    mutating func compose(_ paragraph: WordParagraph, nextBlock: WordBlock? = nil) throws {
        let chain = resolvedStyles.inheritedStyle(for: paragraph.style)
            .map { resolvedStyles.styleChain(startingAt: $0.styleID) } ?? []
        let pageBreakBefore = paragraph.pageBreakBefore || (chain.compactMap(\.pageBreakBefore).last ?? false)
        let keepNext = paragraph.keepNext || (chain.compactMap(\.keepNext).last ?? false)
        let keepLines = paragraph.keepLines || (chain.compactMap(\.keepLines).last ?? false)
        let isRTL = paragraph.isRightToLeft || (chain.compactMap(\.isRightToLeft).last ?? false)

        if pageBreakBefore && current.height > 0 {
            try advanceToNextPage()
        }

        let defaultStyle = paragraph.renderStyle(resolvedStyles: resolvedStyles, chain: chain)
        let pointSize = defaultStyle.fontSize ?? 11
        let effectiveAlignment = paragraph.alignment
            ?? chain.compactMap(\.alignment).last
            ?? (isRTL ? .right : nil)

        let rawLS = paragraph.lineSpacing ?? chain.compactMap(\.lineSpacing).last
            ?? resolvedStyles.defaultLineSpacing ?? 1.08
        let lsRule = paragraph.lineSpacingRule ?? chain.compactMap(\.lineSpacingRule).last
            ?? resolvedStyles.defaultLineSpacingRule ?? .multiple
        let lineSpacing = lsRule == .multiple ? min(10, max(0.5, rawLS)) : rawLS

        let (markerText, levelDef) = marker(for: paragraph.list)
        let listIndent = paragraph.list.map {
            levelDef?.indentLeft ?? (18.0 * Double(1 + min(8, max(0, $0.level))))
        } ?? 0
        let rawLeft = paragraph.indentLeft ?? chain.compactMap(\.indentLeft).last ?? listIndent
        let rawRight = paragraph.indentRight ?? chain.compactMap(\.indentRight).last ?? 0
        let usableWidth = max(12, width - max(0, min(width * 0.6, rawRight)))
        let indent = min(usableWidth - 1, max(0, rawLeft))
        let rawFirst = paragraph.firstLineIndent ?? chain.compactMap(\.firstLineIndent).last
            ?? (markerText != nil ? 0 : (levelDef?.firstLineIndent ?? 0))
        let firstIndent = min(usableWidth - 1, max(0, indent + (markerText == nil ? rawFirst : 0)))

        let (isHeading, headingLvl) = Self.resolveHeadingInfo(for: paragraph.style, chain: chain)
        if current.height > 0 {
            let inheritedBefore = chain.compactMap(\.spacingBefore).last
            spacing = max(spacing, paragraph.spacingBefore ?? inheritedBefore ?? (isHeading ? 12 : 0))
            let keepExtra = (keepNext && nextBlock != nil) ? 28.0 : 0.0
            if (isHeading || keepNext)
                && current.height + spacing + pointSize * 1.3 + 18 + keepExtra > activeColumnMaxHeight - reservedFootnoteHeight {
                try nextColumn()
            }
        }
        if let headingLvl, depth == 0 {
            let text = paragraph.plainText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty {
                recordedHeadings.append(WordRecordedHeading(
                    level: headingLvl, title: text, bookmark: paragraph.bookmarks.first, columnIndex: completed.count
                ))
            }
        }

        var state = WordParagraphLayoutState(
            usableWidth: usableWidth, fullColumnWidth: width, maxColumnHeight: activeColumnMaxHeight,
            firstIndent: firstIndent, indent: indent, pointSize: pointSize,
            effectiveAlignment: effectiveAlignment, effectiveRTL: isRTL,
            defaultStyle: defaultStyle, lineSpacing: lineSpacing,
            lineSpacingRule: lsRule, markerText: markerText
        )
        let effectiveBorders = paragraph.borders ?? chain.compactMap(\.borders).last
        let effectiveShading = paragraph.shadingColor ?? chain.compactMap(\.shadingColor).last
        try layoutParagraphInlines(
            flattenForRendering(paragraph.content), paragraph: paragraph,
            effectiveKeepLines: keepLines, effectiveShading: effectiveShading,
            effectiveBorders: effectiveBorders, state: &state
        )

        let inheritedAfter = chain.compactMap(\.spacingAfter).last
        let fallbackAfter: Double = switch paragraph.style {
        case .heading: 0
        case .title: 4
        default: depth == 0 ? (resolvedStyles.defaultSpacingAfter ?? 8) : 0
        }
        spacing = max(0, paragraph.spacingAfter ?? inheritedAfter ?? fallbackAfter)
    }

    private static func resolveHeadingInfo(
        for style: WordParagraphStyle,
        chain: [WordResolvedStyle]
    ) -> (isHeading: Bool, level: Int?) {
        switch style {
        case .heading(let lvl):
            return (true, min(max(lvl, 1), 9))
        case .title:
            return (true, nil)
        case .custom:
            if let outline = chain.compactMap(\.outlineLevel).last, (0...8).contains(outline) {
                return (true, outline + 1)
            }
            return (false, nil)
        case .normal:
            return (false, nil)
        }
    }

    private mutating func layoutParagraphInlines(
        _ flattened: [WordInline],
        paragraph: WordParagraph,
        effectiveKeepLines: Bool,
        effectiveShading: String?,
        effectiveBorders: WordBorders?,
        state: inout WordParagraphLayoutState
    ) throws {
        for inline in flattened {
            switch inline {
            case .text(let run):
                appendTextInline(run, state: &state)
            case .tab:
                appendTabInline(tabStops: paragraph.tabStops, state: &state)
            case .lineBreak:
                state.flushRuns()
                state.finishLine()
            case .columnBreak:
                state.flushRuns()
                if !state.line.isEmpty { state.finishLine() }
                try emitParagraphLines(
                    state.lineColumns, keepLines: effectiveKeepLines,
                    shadingColor: effectiveShading, borders: effectiveBorders, width: state.usableWidth
                )
                state.lineColumns.removeAll()
                try nextColumn()
            case .pageBreak:
                state.flushRuns()
                if !state.line.isEmpty { state.finishLine() }
                try emitParagraphLines(
                    state.lineColumns, keepLines: effectiveKeepLines,
                    shadingColor: effectiveShading, borders: effectiveBorders, width: state.usableWidth
                )
                state.lineColumns.removeAll()
                try advanceToNextPage()
            case .footnoteReference(let id):
                var supFmt = WordRunFormat(fontSize: state.pointSize, verticalPosition: .superscript)
                supFmt.color = "333333"
                let supStyle = WordRun(String(id), format: supFmt)
                    .renderStyle(inheriting: state.defaultStyle, resolvedStyles: resolvedStyles)
                state.runs.append(TextRun(String(id), style: supStyle))
                if !state.line.footnoteIDs.contains(id) {
                    state.line.footnoteIDs.append(id)
                }
            case .endnoteReference(let id):
                let supFmt = WordRunFormat(fontSize: state.pointSize, verticalPosition: .superscript)
                let supStyle = WordRun(String(id), format: supFmt)
                    .renderStyle(inheriting: state.defaultStyle, resolvedStyles: resolvedStyles)
                state.runs.append(TextRun(String(id), style: supStyle))
            case .math(let math):
                appendMathInline(math, state: &state)
            case .ruby(let ruby):
                appendRubyInline(ruby, state: &state)
            case .image(let image):
                appendImageInline(image, state: &state)
            case .shape(let wordShape):
                appendShapeInline(wordShape, state: &state)
            case .chart(let wordChart):
                appendChartInline(wordChart, state: &state)
            case .preserved(let node):
                if !node.plainText.isEmpty {
                    state.runs.append(TextRun(node.plainText, style: state.defaultStyle))
                }
            case .field, .commentReference, .revision:
                break
            }
        }

        state.flushRuns()
        let endsWithBreak = paragraph.content.last == .pageBreak || paragraph.content.last == .columnBreak
        if !state.line.isEmpty || (state.lineColumns.isEmpty && !endsWithBreak) {
            state.finishLine()
        }

        try emitParagraphLines(
            state.lineColumns,
            keepLines: effectiveKeepLines,
            shadingColor: effectiveShading,
            borders: effectiveBorders,
            width: state.usableWidth
        )
    }
}

// MARK: - Rich Inline Element Handlers (Text, Math, Ruby & Drawings)

extension WordFlow {
    private func appendTextInline(_ run: WordRun, state: inout WordParagraphLayoutState) {
        let style = run.renderStyle(inheriting: state.defaultStyle, resolvedStyles: resolvedStyles)
        let charChain = run.format.styleID.map { resolvedStyles.styleChain(startingAt: $0) } ?? []
        let isAllCaps = run.format.allCaps || (charChain.compactMap(\.allCaps).last ?? false)
        let isSmallCaps = run.format.smallCaps || (charChain.compactMap(\.smallCaps).last ?? false)
        let transformed = (isAllCaps || isSmallCaps) ? run.text.uppercased() : run.text
        let segments = transformed.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        for (index, segment) in segments.enumerated() {
            if index > 0 { state.flushRuns(); state.finishLine() }
            if !segment.isEmpty {
                state.runs.append(TextRun(String(segment), style: style, hyperlink: run.link.map { .url($0) }))
            }
        }
    }

    private func appendTabInline(tabStops: [WordTabStop], state: inout WordParagraphLayoutState) {
        if tabStops.isEmpty {
            state.runs.append(TextRun("\t", style: state.defaultStyle))
            return
        }
        state.flushRuns()
        let currentX = state.line.left + state.line.advance
        guard let stop = tabStops.first(where: { $0.positionPt > currentX + 1 }) else {
            state.runs.append(TextRun("\t", style: state.defaultStyle))
            return
        }
        if stop.alignment == .left {
            let targetAdv = min(
                state.usableWidth - state.line.left,
                max(state.line.advance, stop.positionPt - state.line.left)
            )
            state.appendLeader(
                stop: stop,
                fromAdvance: state.line.advance,
                width: max(0, targetAdv - state.line.advance)
            )
        } else {
            state.pendingTab = WordPendingTabStop(stop: stop, startAdvance: state.line.advance)
        }
    }

    private func appendMathInline(_ math: WordMath, state: inout WordParagraphLayoutState) {
        var mathStyle = state.defaultStyle
        mathStyle.isItalic = true
        mathStyle.fonts = FontSet(
            latin: "Cambria Math",
            eastAsian: state.defaultStyle.fonts.eastAsian ?? "Cambria Math",
            complexScript: "Cambria Math"
        )

        if math.isDisplay {
            state.flushRuns()
            if !state.line.isEmpty { state.finishLine() }
            if !math.nodes.isEmpty {
                let box = OMMLMathRenderer.layout(math.nodes, baseStyle: state.defaultStyle, isDisplay: true)
                let colH = max(box.height + 4, state.pointSize * 1.35)
                let xOffset = max(0, (state.usableWidth - box.width) / 2)
                let yOffset = max(0, (colH - box.height) / 2)
                var mathCol = WordColumn(height: colH)
                mathCol.elements = box.translated(dx: xOffset, dy: yOffset)
                state.lineColumns.append(mathCol)
            } else {
                var ts = WordTypesetter([TextRun(math.text, style: mathStyle)])
                let piece = ts.take(width: max(1, state.usableWidth - state.line.left))
                let frame = SlideFrame.pt(
                    x: max(0, (state.usableWidth - piece.width) / 2),
                    y: 0,
                    width: piece.width,
                    height: max(piece.height, state.pointSize * 1.35)
                )
                let body = TextBody(math.text, style: mathStyle, alignment: .center, insets: .zero)
                var mathCol = WordColumn(height: frame.height.points)
                mathCol.elements.append(.textBox(TextBox(body, frame: frame)))
                state.lineColumns.append(mathCol)
            }
            return
        }

        if !math.nodes.isEmpty && OMMLMathRenderer.hasStructuredConstructs(math.nodes) {
            state.flushRuns()
            let box = OMMLMathRenderer.layout(math.nodes, baseStyle: state.defaultStyle, isDisplay: false)
            if state.line.advance > 0 && state.line.advance + box.width > state.usableWidth - state.line.left {
                state.finishLine()
            }
            state.line.appendMathBox(box, textDescent: state.pointSize * 0.24)
            return
        }

        let parts = math.text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        for (idx, part) in parts.enumerated() {
            if idx > 0 { state.flushRuns(); state.finishLine() }
            if !part.isEmpty {
                state.runs.append(TextRun(String(part), style: mathStyle))
            }
        }
    }

    /// Places furigana (`rt`) directly centered above `base` while keeping `base` on the exact same
    /// baseline (`bottomOffset == 0`) as adjacent runs on the line.
    private func appendRubyInline(_ ruby: WordRuby, state: inout WordParagraphLayoutState) {
        state.flushRuns()
        let baseStyle = WordRun(ruby.base, format: ruby.format)
            .renderStyle(inheriting: state.defaultStyle, resolvedStyles: resolvedStyles)
        let baseFontSz = baseStyle.fontSize ?? state.pointSize
        let rtFontSz = ruby.phoneticFontSize ?? max(5.5, baseFontSz * 0.5)
        var rtStyle = baseStyle
        rtStyle.fontSize = rtFontSz

        var baseTs = WordTypesetter([TextRun(ruby.base, style: baseStyle)])
        let baseMeas = baseTs.take(width: 10_000)
        let rtWidth: Double
        let rtHeight: Double
        if ruby.phonetic.isEmpty {
            rtWidth = 0
            rtHeight = 0
        } else {
            var rtTs = WordTypesetter([TextRun(ruby.phonetic, style: rtStyle)])
            let m = rtTs.take(width: 10_000)
            rtWidth = m.width
            rtHeight = max(m.height, rtFontSz * 1.15)
        }
        let boxW = max(baseMeas.width, rtWidth)
        let baseH = max(baseMeas.height, baseFontSz * 1.2)

        if state.line.advance > 0 && state.line.advance + boxW > state.usableWidth - state.line.left {
            state.finishLine()
        }
        let startX = state.line.advance
        if !ruby.phonetic.isEmpty {
            var rtBody = TextBody(ruby.phonetic, style: rtStyle, alignment: .center, insets: .zero)
            rtBody.wrapsText = false
            let rtFrame = SlideFrame.pt(x: startX, y: 0, width: boxW, height: rtHeight)
            state.line.appendPositioned(.textBox(TextBox(rtBody, frame: rtFrame)), bottomOffset: baseH)
        }
        var baseBody = TextBody(ruby.base, style: baseStyle, alignment: .center, insets: .zero)
        baseBody.wrapsText = false
        let baseFrame = SlideFrame.pt(x: startX, y: 0, width: boxW, height: baseH)
        state.line.appendPositioned(.textBox(TextBox(baseBody, frame: baseFrame)), bottomOffset: 0)
        state.line.advance += boxW
        state.line.height = max(state.line.height, baseH + rtHeight)
        state.line.ascentHeight = max(state.line.ascentHeight, baseH + rtHeight)
    }

    private func placeFloatingDrawing(
        _ buildElement: (SlideFrame) -> SlideElement,
        rawWidth: Double,
        rawHeight: Double,
        hOffset: Double,
        vOffset: Double,
        wrap: WordWrapMode,
        state: inout WordParagraphLayoutState
    ) {
        let factor = min(1, state.fullColumnWidth / rawWidth, state.maxColumnHeight / rawHeight)
        let drawW = rawWidth * factor
        let drawH = rawHeight * factor
        let drawX = max(0, min(state.fullColumnWidth - drawW, hOffset))
        let drawY = max(0, vOffset)
        let frame = SlideFrame.pt(x: drawX, y: drawY, width: drawW, height: drawH)
        let elem = buildElement(frame)
        if wrap == .behindText {
            state.line.backgroundElements.append(elem)
        } else if wrap == .topAndBottom {
            if !state.line.isEmpty { state.finishLine() }
            var floatCol = WordColumn(height: drawH + 4)
            floatCol.elements.append(elem)
            state.lineColumns.append(floatCol)
        } else {
            state.line.fixedElements.append(elem)
            state.line.height = max(state.line.height, drawY + drawH)
        }
    }

    private func appendImageInline(_ image: WordImage, state: inout WordParagraphLayoutState) {
        state.flushRuns()
        guard image.width.isFinite, image.height.isFinite, image.width > 0, image.height > 0 else { return }
        switch image.placement {
        case .inline:
            if state.line.advance > 0 && state.line.advance + image.width > state.usableWidth - state.line.left {
                state.finishLine()
            }
            let factor = min(
                1,
                (state.usableWidth - state.line.left) / image.width,
                state.maxColumnHeight / image.height
            )
            let frame = SlideFrame.pt(
                x: state.line.advance,
                y: 0,
                width: image.width * factor,
                height: image.height * factor
            )
            state.line.append(
                .picture(Picture(image.asset, frame: frame, placement: .stretch, altText: image.altText)),
                frame: frame
            )
        case .floating(let hOffset, let vOffset, let wrap):
            placeFloatingDrawing(
                { frame in .picture(Picture(image.asset, frame: frame, placement: .stretch, altText: image.altText)) },
                rawWidth: image.width,
                rawHeight: image.height,
                hOffset: hOffset,
                vOffset: vOffset,
                wrap: wrap,
                state: &state
            )
        }
    }

    private func appendShapeInline(_ wordShape: WordShape, state: inout WordParagraphLayoutState) {
        state.flushRuns()
        guard wordShape.width.isFinite, wordShape.height.isFinite,
              wordShape.width > 0, wordShape.height > 0 else { return }
        let textBody = buildShapeTextBody(wordShape)
        let fill: FillStyle = wordShape.fillColor.map { .solid(.hex($0)) } ?? .none
        let stroke: StrokeStyle? = wordShape.strokeColor.map {
            StrokeStyle(
                width: .pt(max(0.5, wordShape.strokeWidth)),
                color: .hex($0),
                dash: wordShape.isDashed ? .dash : .solid
            )
        }
        let makeShape = { (frame: SlideFrame) -> SlideElement in
            .shape(AutoShape(
                wordShape.geometry,
                customGeometry: wordShape.customGeometry,
                frame: frame,
                fill: fill,
                stroke: stroke,
                text: textBody,
                rotation: .degrees(wordShape.rotationDegrees)
            ))
        }

        switch wordShape.placement {
        case .inline:
            if state.line.advance > 0 && state.line.advance + wordShape.width > state.usableWidth - state.line.left {
                state.finishLine()
            }
            let factor = min(
                1,
                (state.usableWidth - state.line.left) / wordShape.width,
                state.maxColumnHeight / wordShape.height
            )
            let frame = SlideFrame.pt(
                x: state.line.advance,
                y: 0,
                width: wordShape.width * factor,
                height: wordShape.height * factor
            )
            state.line.append(makeShape(frame), frame: frame)
        case .floating(let hOffset, let vOffset, let wrap):
            placeFloatingDrawing(
                makeShape,
                rawWidth: wordShape.width,
                rawHeight: wordShape.height,
                hOffset: hOffset,
                vOffset: vOffset,
                wrap: wrap,
                state: &state
            )
        }
    }

    private func buildShapeTextBody(_ wordShape: WordShape) -> TextBody? {
        var shapeCounters: [Int: [Int: Int]] = [:]
        let textParagraphs: [TextParagraph] = wordShape.textBlocks.compactMap { blk in
            guard case .paragraph(let p) = blk else { return nil }
            let pChain = resolvedStyles.inheritedStyle(for: p.style)
                .map { resolvedStyles.styleChain(startingAt: $0.styleID) } ?? []
            let pStyle = p.renderStyle(resolvedStyles: resolvedStyles, chain: pChain)
            var tRuns: [TextRun] = []
            if let list = p.list {
                let mText = WordNumberingFormatter.formatMarker(
                    for: list, numbering: numberingMap, counters: &shapeCounters
                ).marker
                if !mText.isEmpty { tRuns.append(TextRun("\(mText) ", style: pStyle)) }
            } else {
                shapeCounters[0] = nil
            }
            for item in flattenForRendering(p.content) {
                switch item {
                case .text(let r):
                    let rStyle = r.renderStyle(inheriting: pStyle, resolvedStyles: resolvedStyles)
                    tRuns.append(TextRun(r.text, style: rStyle, hyperlink: r.link.map { .url($0) }))
                case .math(let m):
                    var mStyle = pStyle
                    mStyle.isItalic = true
                    tRuns.append(TextRun(m.text, style: mStyle))
                case .ruby(let rb):
                    tRuns.append(TextRun(rb.base, style: pStyle))
                case .lineBreak:
                    tRuns.append(.lineBreak)
                default:
                    break
                }
            }
            if tRuns.isEmpty { tRuns = [TextRun(p.plainText, style: pStyle)] }
            let align: TextAlignment = switch p.alignment {
            case .left: .leading
            case .right: .trailing
            case .justify: .justified
            case .center, nil: .center
            }
            var paraStyle = ParagraphStyle(alignment: align)
            paraStyle.isRightToLeft = p.isRightToLeft
            return TextParagraph(runs: tRuns, style: paraStyle)
        }
        guard !textParagraphs.isEmpty else { return nil }
        let anchor: VerticalTextAnchor = switch wordShape.verticalAlignment {
        case .top: .top
        case .center: .middle
        case .bottom: .bottom
        }
        return TextBody(
            paragraphs: textParagraphs,
            insets: SlideInsets(
                top: .pt(wordShape.padding.top),
                leading: .pt(wordShape.padding.left),
                bottom: .pt(wordShape.padding.bottom),
                trailing: .pt(wordShape.padding.right)
            ),
            verticalAnchor: anchor
        )
    }

    private func appendChartInline(_ wordChart: WordChart, state: inout WordParagraphLayoutState) {
        state.flushRuns()
        guard wordChart.width.isFinite, wordChart.height.isFinite,
              wordChart.width > 0, wordChart.height > 0 else { return }
        switch wordChart.placement {
        case .inline:
            if !state.line.isEmpty { state.finishLine() }
            let factor = min(
                1,
                (state.usableWidth - state.line.left) / wordChart.width,
                state.maxColumnHeight / wordChart.height
            )
            let frame = SlideFrame.pt(
                x: state.line.left,
                y: 0,
                width: wordChart.width * factor,
                height: wordChart.height * factor
            )
            var chartCol = WordColumn(height: frame.height.points)
            chartCol.elements.append(.chart(ChartElement(wordChart.chart, frame: frame)))
            state.lineColumns.append(chartCol)
        case .floating(let hOffset, let vOffset, let wrap):
            placeFloatingDrawing(
                { frame in .chart(ChartElement(wordChart.chart, frame: frame)) },
                rawWidth: wordChart.width,
                rawHeight: wordChart.height,
                hOffset: hOffset,
                vOffset: vOffset,
                wrap: wrap,
                state: &state
            )
        }
    }

    func flattenForRendering(_ inlines: [WordInline]) -> [WordInline] {
        var result: [WordInline] = []
        for item in inlines {
            switch item {
            case .revision(let rev):
                if rev.type == .insertion {
                    result += flattenForRendering(rev.content)
                }
            case .field(let field):
                let tokenText: String
                switch field.kind {
                case .page:
                    tokenText = wordDynamicPageToken
                case .numPages:
                    tokenText = wordDynamicNumPagesToken
                case .toc:
                    tokenText = field.cachedResult ?? ""
                default:
                    tokenText = field.evaluatedText(
                        pageNumber: fieldContext.displayPage,
                        totalPages: fieldContext.totalPages
                    )
                }
                if !tokenText.isEmpty {
                    result.append(.text(WordRun(tokenText, format: field.format)))
                }
            case .commentReference:
                break
            default:
                result.append(item)
            }
        }
        return result
    }

    private mutating func emitParagraphLines(
        _ lineColumns: [WordColumn],
        keepLines: Bool,
        shadingColor: String?,
        borders: WordBorders?,
        width: Double
    ) throws {
        guard !lineColumns.isEmpty else { return }

        let totalParaHeight = lineColumns.reduce(0.0) { $0 + $1.height }
        if keepLines && lineColumns.count > 1 && current.height > 0 {
            let available = activeColumnMaxHeight - reservedFootnoteHeight
            if current.height + spacing + totalParaHeight > available && totalParaHeight <= available {
                try nextColumn()
            }
        }

        let hasDecorations = shadingColor != nil || borders != nil
        if !hasDecorations {
            for col in lineColumns { try place(col) }
            return
        }

        var blockCol = WordColumn(height: totalParaHeight)
        if let shdHex = shadingColor {
            let bgFrame = SlideFrame.pt(x: 0, y: 0, width: width, height: max(1, totalParaHeight))
            blockCol.backgroundElements.append(
                .shape(AutoShape(.rectangle, frame: bgFrame, fill: .solid(.hex(shdHex)), stroke: nil))
            )
        }
        var yCursor = 0.0
        for col in lineColumns {
            blockCol.backgroundElements += col.backgroundTranslated(x: 0, y: yCursor)
            blockCol.elements += col.translated(x: 0, y: yCursor)
            for fnID in col.footnoteIDs where !blockCol.footnoteIDs.contains(fnID) {
                blockCol.footnoteIDs.append(fnID)
            }
            yCursor += col.height
        }
        if let borders {
            Self.appendBorderShapesStatic(
                borders,
                rect: WordBorderRect(x: 0, y: 0, w: width, h: max(1, totalParaHeight)),
                into: &blockCol.elements
            )
        }
        if totalParaHeight <= activeColumnMaxHeight - reservedFootnoteHeight {
            try place(blockCol)
        } else {
            for col in lineColumns { try place(col) }
        }
    }
}
