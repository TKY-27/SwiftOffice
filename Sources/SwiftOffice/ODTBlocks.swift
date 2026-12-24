import SwiftDOCX
import SwiftOfficeCore

extension ODTContentReader {
    struct Flow {
        var master: String?
        /// That of the first paragraph.
        var first: String?
        var after: ODFBreak?
        var started = false

        // A break after one block and a break before the next share a single boundary.
        mutating func begin(_ style: ODFResolvedStyle) -> ODFBreak {
            let previous = after
            after = style.breakAfter
            var changed = false
            if let name = style.masterPage, !name.isEmpty {
                changed = started && master != name
                master = name
            }
            if !started { first = master }
            started = true
            if changed || style.breakBefore == .page || previous == .page { return .page }
            if style.breakBefore == .column || previous == .column { return .column }
            return .auto
        }
    }

    // Ranges cannot span stories, but comment and note IDs belong to the whole document.
    func separateStory(
        _ node: SwiftOfficeCore.XMLElement, moveAnchors: Bool = false, state: inout ReadState
    ) throws(OfficeError) -> [WordBlock] {
        let outer = state.active
        let flow = state.flow
        let moving = state.moveCommentAnchors
        let (counts, numbers) = (state.listCounts, state.listNumbers)
        state.listCounts = [:]
        state.listNumbers.startStory()
        state.active = [:]
        state.flow = Flow()
        state.moveCommentAnchors = moving || moveAnchors
        defer {
            state.active = outer; state.flow = flow; state.moveCommentAnchors = moving
            (state.listCounts, state.listNumbers) = (counts, numbers)
        }
        return try parseBlocks(in: node, listStack: [], state: &state)
    }

    static func controlLabels(_ forms: SwiftOfficeCore.XMLElement) -> [String: String] {
        var stack = [forms]
        var labels: [String: String] = [:]
        while let control = stack.popLast() {
            stack.append(contentsOf: control.elementChildren)
            guard let id = ODFXML.attr(control, "form:id", local: "id") else { continue }
            let label = ODFXML.attr(control, "form:label", local: "label")
            switch ODFXML.localName(of: control.name) {
            case "text", "textarea", "formatted-text", "combobox", "number", "date", "time":
                labels[id] = ODFXML.attr(control, "form:current-value", local: "current-value") ?? label
            case "button", "fixed-text", "checkbox", "radio", "group-box": labels[id] = label
            default: continue
            }
        }
        return labels
    }

    static func isDrawing(_ node: SwiftOfficeCore.XMLElement) -> Bool {
        switch ODFXML.localName(of: node.name) {
        case "frame", "custom-shape", "rect", "ellipse", "circle", "polygon", "polyline", "regular-polygon", "path",
             "caption", "line", "connector", "measure", "control", "page-thumbnail", "scene": true
        default: false
        }
    }

    func drawing(_ node: SwiftOfficeCore.XMLElement, state: inout ReadState) throws(OfficeError) -> [WordInline] {
        func dimension(_ name: String) -> Double? {
            let value = ODFXML.attr(node, "svg:" + name, local: name)
            guard let points = ODFXML.parseLengthPoints(value), points.isFinite else { return nil }
            return min(1_000_000, max(-1_000_000, points))
        }
        let anchor = ODFXML.attr(node, "text:anchor-type", local: "anchor-type")
        let x = dimension("x"), y = dimension("y")
        let floats = anchor != "as-char" && (x != nil || y != nil || anchor != nil)
        let placement: WordImagePlacement = floats
            ? .floating(horizontalOffset: x ?? 0, verticalOffset: y ?? 0, wrap: .square) : .inline
        let horizontal: WordHorizontalAnchor = anchor == "page" ? .page : (anchor == "char" ? .character : .column)
        let vertical: WordVerticalAnchor = anchor == "page" ? .page : .paragraph
        let box = ODFXML.firstChild(node, local: "text-box")
        let children = node.elementChildren.map { ODFXML.localName(of: $0.name) }
        if children.contains(where: { ["object", "object-ole", "plugin", "applet", "floating-frame"].contains($0) }) {
            state.report.dropped("Embedded objects")
        }
        if box == nil, let image = try parseFrameImage(node), case .image(var asset) = image {
            asset.placement = placement
            asset.horizontalAnchor = horizontal
            asset.verticalAnchor = vertical
            return [.image(asset)]
        }
        if children.contains("image") { state.report.dropped("Pictures") }
        var blocks = try separateStory(box ?? node, state: &state)
        if ODFXML.hasLocalName(node, "control"), let id = ODFXML.attr(node, "draw:control", local: "control"),
           let label = state.controls[id], !label.isEmpty {
            blocks.append(.paragraph(WordParagraph(content: [.text(WordRun(label))])))
        }
        guard !blocks.isEmpty else {
            if !children.contains("image") { state.report.dropped("Drawing objects") }
            return []
        }
        let shape = WordShape(
            width: max(1, dimension("width") ?? 180), height: max(1, dimension("height") ?? 72),
            fillColor: nil, strokeColor: nil, verticalAlignment: .top, textBlocks: blocks,
            placement: placement, horizontalAnchor: horizontal, verticalAnchor: vertical
        )
        return [.shape(shape)]
    }

    func indexBlocks(_ node: SwiftOfficeCore.XMLElement, state: inout ReadState) throws(OfficeError) -> [WordBlock] {
        guard let body = ODFXML.firstChild(node, local: "index-body") else { return [] }
        let blocks = try parseBlocks(in: body, listStack: [], state: &state)
        guard ODFXML.hasLocalName(node, "table-of-content"), !blocks.isEmpty else { return blocks }
        var lines: [String] = []
        for block in blocks {
            guard case .paragraph(let paragraph) = block else { return blocks }
            if paragraph.startsNewPage == true || !paragraph.bookmarks.isEmpty { return blocks }
            for inline in paragraph.content {
                switch inline {
                case .text, .tab, .lineBreak: continue
                default: return blocks
                }
            }
            lines.append(paragraph.plainText)
        }
        let source = ODFXML.firstChild(node, local: "table-of-content-source")
        let level = source.flatMap { ODFXML.attr($0, "text:outline-level", local: "outline-level") }.flatMap(Int.init)
        return [.paragraph(WordParagraph(content: [.field(.toc(maxLevel: level ?? 3, cachedResult: lines.joined(separator: "\n")))]))]
    }

    func readHeaders(
        _ masters: SwiftOfficeCore.XMLElement, section: inout WordSection, state: inout ReadState
    ) throws(OfficeError) {
        // Templates can contain unused master pages with unrelated headers.
        let firstComment = state.comments.count
        let pages = masters.elementChildren.filter { ODFXML.hasLocalName($0, "master-page") }
        var next: [String: String] = [:]
        for page in pages {
            if let name = ODFXML.attr(page, "style:name", local: "name") {
                next[name] = ODFXML.attr(page, "style:next-style-name", local: "next-style-name")
            }
        }
        var used = state.masters
        if let first = pages.first, let name = ODFXML.attr(first, "style:name", local: "name") { used.insert(name) }
        var pending = Array(used)
        while let name = pending.popLast() {
            if let target = next[name], used.insert(target).inserted { pending.append(target) }
        }
        for master in pages {
            if let name = ODFXML.attr(master, "style:name", local: "name"), !used.contains(name) { continue }
            for node in master.elementChildren {
                let key: WritableKeyPath<WordSection, [WordBlock]?>
                switch ODFXML.localName(of: node.name) {
                case "header": key = \.header
                case "footer": key = \.footer
                case "header-left": key = \.evenPageHeader
                case "footer-left": key = \.evenPageFooter
                case "header-first": key = \.firstPageHeader
                case "footer-first": key = \.firstPageFooter
                default: continue
                }
                guard ODFXML.attr(node, "style:display", local: "display") != "false" else { continue }
                let blocks = try separateStory(node, moveAnchors: true, state: &state)
                if blocks.isEmpty { continue }
                if section[keyPath: key] != nil { state.report.dropped("Separate master page layouts") }
                section[keyPath: key] = (section[keyPath: key] ?? []) + blocks
            }
        }
        section.hasDifferentFirstPage = section.firstPageHeader != nil || section.firstPageFooter != nil
        // LibreOffice refuses DOCX with comment references inside header, footer or note parts.
        let references = state.comments.dropFirst(firstComment).map { WordInline.commentReference($0.id) }
        guard !references.isEmpty else { return }
        if let index = section.blocks.firstIndex(where: { if case .paragraph = $0 { return true }; return false }),
           case .paragraph(var paragraph) = section.blocks[index] {
            paragraph.content.insert(contentsOf: references, at: 0)
            section.blocks[index] = .paragraph(paragraph)
        } else {
            section.blocks.insert(.paragraph(WordParagraph(content: references)), at: 0)
        }
    }
}

extension ODTContentReader {
    func parseList(
        _ listElem: SwiftOfficeCore.XMLElement,
        listStack: [ListContext],
        state: inout ReadState,
        into blocks: inout [WordBlock]
    ) throws(OfficeError) {
        let styleName = ODFXML.attr(listElem, "text:style-name", local: "style-name") ?? listStack.last?.styleName
        let level = min(8, listStack.count)
        var nextStack = listStack
        nextStack.append(ListContext(styleName: styleName, level: level))
        if let name = ODFXML.attr(listElem, "text:continue-list", local: "continue-list") {
            state.listCounts = state.finishedLists[name] ?? [:]
        } else if ODFXML.attr(listElem, "text:continue-numbering", local: "continue-numbering") != "true" {
            state.listCounts = state.listCounts.filter { $0.key < level }
        }
        defer {
            if let name = ODFXML.attr(listElem, "xml:id", local: "id") { state.finishedLists[name] = state.listCounts }
        }
        for item in listElem.elementChildren {
            let local = ODFXML.localName(of: item.name)
            if local == "list-item" || local == "list-header" {
                nextStack[nextStack.count - 1].start = ODFXML.attr(item, "text:start-value", local: "start-value").flatMap(Int.init)
                blocks.append(contentsOf: try parseBlocks(in: item, listStack: nextStack, state: &state))
            }
        }
    }

    /// Word counts on by itself. Only an item with another number restarts the list there.
    func nextItem(of list: ListContext, state: inout ReadState) -> WordListItem {
        guard catalog.isNumberedList(styleName: list.styleName, level: list.level) else {
            return WordListItem(kind: .bullet, level: list.level)
        }
        let following = state.listCounts[list.level].map { $0 &+ 1 }
        let number = list.start ?? following ?? catalog.listStart(styleName: list.styleName, level: list.level)
        state.listCounts = state.listCounts.filter { $0.key < list.level }
        state.listCounts[list.level] = number
        var item = WordListItem(kind: .numbered, level: list.level)
        var numbers = state.listNumbers
        if numbers.next(for: item) != number, (0...Int(Int32.max)).contains(number) {
            (item.restartsNumbering, item.startAt) = (true, number)
            numbers = state.listNumbers
            _ = numbers.next(for: item)
        }
        state.listNumbers = numbers
        return item
    }
}
