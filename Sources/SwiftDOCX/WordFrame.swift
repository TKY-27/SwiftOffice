import SwiftOfficeCore
import SwiftOfficeRender

/// `w:framePr` (ISO/IEC 29500-1, 17.3.1.11): where a paragraph stands outside the text. Lengths are in points.
struct WordFrame: Sendable, Hashable {
    enum HeightRule { case auto, atLeast, exact }
    enum Wrap { case around, largerSide, below, none }
    enum DropCap { case drop, margin }

    /// `nil` for a frame as wide as its content.
    let width: Double?
    let height: Double?
    let heightRule: HeightRule
    /// Distances of the text on each side.
    let topSpace: Double
    let bottomSpace: Double
    let leftSpace: Double
    let rightSpace: Double
    let horizontalAnchor: WordHorizontalAnchor
    let verticalAnchor: WordVerticalAnchor
    let x: Double
    let y: Double
    let horizontalAlignment: String?
    let verticalAlignment: String?
    let wrap: Wrap
    let dropCap: DropCap?
    /// A paragraph cancels the frame of its style with the settings of text without a frame.
    let isFrame: Bool

    /// The attributes of a style or paragraph on top of those it inherits. Each replaces the one it inherits, and those
    /// that say the same in two ways replace each other.
    static func attributes(_ element: SwiftOfficeCore.XMLElement?, over inherited: [String: String] = [:]) -> [String: String] {
        guard let element else { return inherited }
        let own = Dictionary(element.attributes.map { ($0.localName, $0.value) }, uniquingKeysWith: { first, _ in first })
        return inherited.filter { name, _ in
            !Self.pairs.contains { $0.contains(name) && $0.contains { own[$0] != nil } }
        }.merging(own) { $1 }
    }

    private static let pairs = [["x", "xAlign"], ["y", "yAlign"], ["h", "hRule"], ["dropCap", "lines"]]

    init(_ attributes: [String: String]) {
        // Word allows 22 inches.
        func points(_ name: String, from least: Double = 0) -> Double? {
            guard let value = attributes[name].flatMap(Double.init), value.isFinite, value != 0 else { return nil }
            return min(1_584, max(least, value / 20))
        }
        (width, height) = (points("w"), points("h"))
        (x, y) = (points("x", from: -1_584) ?? 0, points("y", from: -1_584) ?? 0)
        let (horizontal, vertical) = (points("hSpace") ?? 0, points("vSpace") ?? 0)
        (topSpace, bottomSpace) = (points("topFromText") ?? vertical, points("bottomFromText") ?? vertical)
        (leftSpace, rightSpace) = (points("leftFromText") ?? horizontal, points("rightFromText") ?? horizontal)
        heightRule = switch attributes["hRule"] {
        case "exact": .exact
        case "auto": .auto
        default: .atLeast
        }
        horizontalAnchor = switch attributes["hAnchor"] {
        case "page": .page
        case "margin": .margin
        default: .column
        }
        verticalAnchor = switch attributes["vAnchor"] {
        case "page": .page
        case "text": .paragraph
        // LibreOffice found out from documents of Word that this is the margin.
        default: .margin
        }
        horizontalAlignment = attributes["xAlign"]
        // Nothing is aligned with the text above or below.
        verticalAlignment = verticalAnchor == .paragraph ? nil : attributes["yAlign"]
        wrap = switch attributes["wrap"] {
        case "auto", "through": .largerSide
        case "notBeside": .below
        case "none": .none
        default: .around
        }
        dropCap = switch attributes["dropCap"] {
        case "drop": .drop
        case "margin": .margin
        default: nil
        }
        isFrame = width != nil || height != nil || x != 0 || y != 0 || dropCap != nil
            || (horizontalAlignment ?? "left") != "left" || (verticalAlignment ?? "inline") != "inline"
            || horizontalAnchor != .column || verticalAnchor != .margin || !["auto", nil].contains(attributes["wrap"])
    }

    /// The place of a table, which says the same in other words.
    init(table position: SwiftOfficeCore.XMLElement) {
        let names = [
            "tblpX": "x", "tblpXSpec": "xAlign", "tblpY": "y", "tblpYSpec": "yAlign", "horzAnchor": "hAnchor", "vertAnchor": "vAnchor"
        ]
        var attributes = ["wrap": "around"]
        for attribute in position.attributes {
            attributes[names[attribute.localName] ?? attribute.localName] = attribute.value
        }
        self.init(attributes)
    }

    /// The frame stands at the height of the paragraph below it.
    var isAtText: Bool {
        verticalAnchor == .paragraph || verticalAlignment == "inline" || (verticalAlignment == nil && y == 0)
    }
}

/// Frames that wait for the paragraph below them, which they are placed with.
struct WordPendingFrames {
    var objects: [WordInline] = []
    /// Those that stand right at the text. LibreOffice found out that Word does not let these cover each other.
    var atText: [WordFloatingObject] = []
    var headings: [WordRecordedHeading] = []
}

// MARK: - Layout

extension WordFlow {
    /// The paragraph's own frame or the one of its style.
    private func frame(of paragraph: WordParagraph) -> WordFrame? {
        let own = paragraph.source.value?.firstChild("pPr")?.firstChild(localName: "framePr")
        let inherited = resolvedStyles.paragraphChain(for: paragraph).reduce([:]) { WordFrame.attributes($1.frame, over: $0) }
        let attributes = WordFrame.attributes(own, over: inherited)
        guard !attributes.isEmpty else { return nil }
        let frame = WordFrame(attributes)
        return frame.isFrame ? frame : nil
    }

    /// Lays out the frames that start at `index` and returns the index of the block after them. Paragraphs with the same
    /// settings share a frame.
    mutating func takeFrames(from blocks: [WordBlock], at index: Int, into frames: inout WordPendingFrames) throws -> Int {
        var end = index
        while end < blocks.count, case .paragraph(let first) = blocks[end], let frame = frame(of: first) {
            var paragraphs = [first]
            end += 1
            scan: while end < blocks.count {
                switch blocks[end] {
                case .paragraph(let next) where self.frame(of: next) == frame: paragraphs.append(next)
                case .preserved(let node) where node.plainText.isEmpty: break
                default: break scan
                }
                end += 1
            }
            if let object = try object(for: frame, paragraphs, with: &frames) {
                frames.objects.append(object)
                continue
            }
            for paragraph in paragraphs { try compose(paragraph, with: &frames) }
        }
        return end
    }

    /// The frame as a floating object, or `nil` if its paragraphs have to stay in the text: with a page break or a
    /// footnote in them, or higher than the text of a page.
    private mutating func object(
        for frame: WordFrame, _ paragraphs: [WordParagraph], with frames: inout WordPendingFrames
    ) throws -> WordInline? {
        guard let page = pageSetup else { return nil }
        let borders = sharedBorders(paragraphs)
        let blocks = paragraphs.map { paragraph in
            var paragraph = paragraph
            if borders != nil { paragraph.borders = WordBorders() }
            return WordBlock.paragraph(paragraph)
        }
        var hasFootnote = false
        WordNoteNumbers.visitReferences(in: blocks) { if case .footnoteReference = $0 { hasFootnote = true } }
        guard !hasFootnote else { return nil }
        let frameWidth = try max(1, min(page.width, frame.width ?? contentWidth(of: paragraphs)))
        var flow = frameFlow(width: frameWidth)
        try flow.compose(blocks)
        var frameHeight = flow.current.height + flow.spacing
        var isClipped = false
        if let height = frame.height, frame.heightRule != .auto {
            isClipped = frame.heightRule == .exact && frameHeight > height
            frameHeight = isClipped ? height : max(height, frameHeight)
        }
        guard flow.completed.isEmpty, isClipped || frameHeight <= page.height else { return nil }
        frameHeight = max(1, min(page.height, frameHeight))
        counters = flow.counters
        var content = WordColumn(height: frameHeight)
        content.elements = flow.current.placedBackground(x: 0, y: 0) + flow.current.placed(x: 0, y: 0)
        if isClipped {
            let area = OfficeFrame.pt(x: 0, y: 0, width: frameWidth, height: frameHeight)
            var group = ShapeGroup(frame: area, childCoordinateFrame: area, elements: content.elements)
            group.clipsToFrame = true
            content.elements = [.group(group)]
        }
        content = WordParagraphBreakRules(
            keepsLinesTogether: true, widowControl: false, shading: nil, borders: borders,
            left: 0, right: frameWidth
        ).decorate([content])
        frames.headings += flow.recordedHeadings
        return try inline(content, width: frameWidth, in: frame, with: &frames)
    }

    /// `content` as an object in the paragraph below it.
    private mutating func inline(
        _ content: WordColumn, width frameWidth: Double, in frame: WordFrame, with frames: inout WordPendingFrames
    ) throws -> WordInline {
        let frameHeight = content.height
        let place = try stacked(WordFloatingObject(frame, width: frameWidth, height: frameHeight), in: &frames)
        var node = WordPreservedElement(xml: SwiftOfficeCore.XMLElement("w:framePr"))
        node.drawing.value = WordKeptDrawing(WordDrawnObject(
            root: WordDrawnObject.Part(width: frameWidth, height: frameHeight, content: .placed(content.elements)), floating: place
        ))
        return .preserved(node)
    }

    /// Puts a table that has a place of its own (`w:tblpPr`) with the frames. `false` if it has to stay in the text: with a
    /// footnote in it, or higher than the text of a page.
    mutating func takeTable(_ table: WordTable, into frames: inout WordPendingFrames) throws -> Bool {
        let properties = table.source.value?.firstChild("tblPr")
        guard pageSetup != nil, let position = properties?.firstChild(localName: "tblpPr") else { return false }
        var hasFootnote = false
        WordNoteNumbers.visitReferences(in: [.table(table)]) { if case .footnoteReference = $0 { hasFootnote = true } }
        guard !hasFootnote else { return false }
        var flow = frameFlow(width: width)
        guard let tableWidth = try flow.composeAtEdge(table), flow.completed.isEmpty,
              flow.current.height <= fullHeight else { return false }
        counters = flow.counters
        var content = WordColumn(height: max(1, flow.current.height))
        content.elements = flow.current.placedBackground(x: 0, y: 0) + flow.current.placed(x: 0, y: 0)
        frames.headings += flow.recordedHeadings
        frames.objects.append(try inline(content, width: tableWidth, in: WordFrame(table: position), with: &frames))
        return true
    }

    /// Moves a frame that stands right at the text below those above it. A long row of them goes on in the next column.
    private mutating func stacked(_ frame: WordFloatingObject, in frames: inout WordPendingFrames) throws -> WordFloatingObject {
        guard frame.vertical == .paragraph, frame.movesText, abs(frame.verticalOffset) < 0.6 else { return frame }
        var place = placed(frame, below: frames.atText)
        let bottom = current.height + spacing + place.verticalOffset + frame.height
        if !frames.atText.isEmpty, bottom > effectiveColumnLimit(adding: []) {
            try self.place(&frames)
            try nextColumn()
            place = frame
        }
        frames.atText.append(place)
        return place
    }

    /// Borders that all paragraphs share stand around the frame.
    private func sharedBorders(_ paragraphs: [WordParagraph]) -> WordBorders? {
        let borders = paragraphs.map {
            $0.borders ?? WordTextCascade(sheet: resolvedStyles, table: [], paragraph: $0).inherited(\.borders)
        }
        return borders.allSatisfy { $0 == borders.first } ? borders.first ?? nil : nil
    }

    /// The content of a frame has no page of its own, so that objects in it count from its corner.
    private func frameFlow(width: Double) -> WordFlow {
        var flow = WordFlow(
            width: width, height: 100_000, depth: depth, resolvedStyles: resolvedStyles, numberingMap: numberingMap,
            noteNumbers: noteNumbers, defaultCellTextDirection: defaultCellTextDirection, fieldContext: fieldContext,
            linePitch: linePitch, counters: counters
        )
        flow.fieldContext.columnsPerPage = 1
        return flow
    }

    /// The width of the longest line.
    private func contentWidth(of paragraphs: [WordParagraph]) throws -> Double {
        var flow = frameFlow(width: width)
        var widest = 0.0
        for var paragraph in paragraphs {
            let cascade = WordTextCascade(sheet: resolvedStyles, table: [], paragraph: paragraph)
            let isRightToLeft = paragraph.isRightToLeft ?? cascade.inherited(\.isRightToLeftParagraph) ?? false
            let indent = max(0, paragraph.indentRight ?? cascade.inherited(\.indentRight) ?? 0)
            // All lines start at the edge. Borders are as wide as the frame.
            (paragraph.alignment, paragraph.borders) = (.left, WordBorders())
            let count = flow.current.elements.count
            try flow.compose(paragraph)
            for frame in flow.current.elements.dropFirst(count).lazy.compactMap(\.frame) {
                widest = max(widest, indent + (isRightToLeft ? width - frame.x.points : frame.maxX.points))
            }
        }
        return min(width, widest + 0.5)
    }

    /// Lays out a paragraph with the frames above it.
    @discardableResult
    mutating func compose(_ paragraph: WordParagraph, with frames: inout WordPendingFrames) throws -> Int {
        guard !frames.objects.isEmpty else { return try compose(paragraph) }
        defer { frames = WordPendingFrames() }
        let (before, text) = ([self], paragraph)
        var paragraph = paragraph
        // The frames move to the next page with the text of the paragraph.
        let start = paragraph.content.prefix { $0 == .pageBreak || $0 == .columnBreak }.count
        paragraph.content.insert(contentsOf: frames.objects, at: start < paragraph.content.count ? start : 0)
        let (headingCount, areaCount) = (recordedHeadings.count, wrapAreas[0]?.count ?? 0)
        let column = try compose(paragraph)
        let page = column / max(1, fieldContext.columnsPerPage)
        if !isMargin, !(column < completed.count ? completed[column] : current).fits(in: height(ofPage: page)), let start = before.first {
            // The frames alone fill the column, so the text goes to the next one without them.
            self = start
            try place(&frames)
            try nextColumn()
            return try compose(text)
        }
        record(frames.headings, at: headingCount, column: column)
        if isMargin, let areas = wrapAreas[0]?.dropFirst(areaCount), !areas.isEmpty {
            // Of the text in a header or footer, only this paragraph makes way for them.
            let own = areas.prefix(frames.objects.count(where: { WordFloatingObject($0)?.movesText == true }))
            wrapAreas[0]?.removeSubrange(own.indices)
            wrapAreas[Self.bodyOnly, default: []] += own
        }
        return column
    }

    /// Places frames that no paragraph follows.
    mutating func place(_ frames: inout WordPendingFrames) throws {
        guard !frames.objects.isEmpty else { return }
        defer { frames = WordPendingFrames() }
        for inline in frames.objects {
            guard case .preserved(let node) = inline, let root = node.drawing.value?.object?.root,
                  let object = WordFloatingObject(inline) else { continue }
            let isTooHigh = object.vertical == .paragraph && current.height + spacing + object.height > effectiveColumnLimit(adding: [])
            if !isAtTop, isTooHigh || (object.movesText && pushedAnchors.contains(anchorCount)) { try nextColumn() }
            let top = current.height + spacing
            reserveAreas(for: [inline], paragraphTop: top, lead: 0)
            if object.movesText {
                anchorColumns[anchorCount] = completed.count
                anchorCount += 1
            }
            guard let element = try element(for: root, frame: .zero) else { continue }
            var column = WordColumn()
            placeFloatingDrawing(element, object, top: top, lead: 0, in: &column)
            current.elements += column.translated(x: 0, y: top)
            current.pageElements += column.pageElements
        }
        record(frames.headings, at: recordedHeadings.count, column: completed.count)
    }

    private mutating func record(_ headings: [WordRecordedHeading], at index: Int, column: Int) {
        recordedHeadings.insert(contentsOf: headings.map {
            WordRecordedHeading(level: $0.level, title: $0.title, bookmarks: $0.bookmarks, columnIndex: column, isRead: $0.isRead)
        }, at: index)
    }
}
