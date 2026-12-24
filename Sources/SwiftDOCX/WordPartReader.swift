import Foundation
import SwiftOfficeCore
import SwiftOfficeRender

// MARK: - WordPartReader (Blocks, Paragraphs and Multi-Paragraph TOC/Comment Tracking)

struct WordUnclosedTOCInfo {
    var maxLevel: Int
    var format: WordRunFormat
    var depth: Int
    var firstLine: String
}

struct WordParsedFontInfo {
    var latin: String?
    var eastAsian: String?
    var complexScript: String?
    var slots: WordFontSlots
}

struct WordPartReader {
    let package: OPCPackage
    let partPath: String
    let limits: SecurityLimits
    let theme: WordThemeMap
    let styles: WordStyleSheet
    let numbering: WordNumberingMap
    let relationships: [String: OPCRelationship]
    let inScopeNamespaces: [String: String]
    let origins: WordOriginCounter
    var token: WordImportToken { origins.token }

    private struct MultiParagraphTOCTracker {
        /// The `w:p` elements read so far and the range markers between them.
        var elements: [SwiftOfficeCore.XMLElement]
        var blockIndex: Int
        var maxLevel: Int
        var format: WordRunFormat
        var depth: Int
        var cachedLines: [String]
    }

    init(
        package: OPCPackage,
        partPath: String,
        limits: SecurityLimits,
        theme: WordThemeMap,
        styles: WordStyleSheet,
        numbering: WordNumberingMap,
        inScopeNamespaces: [String: String] = [:],
        origins: WordOriginCounter
    ) {
        self.package = package
        self.partPath = partPath
        self.limits = limits
        self.theme = theme
        self.styles = styles
        self.numbering = numbering
        self.inScopeNamespaces = inScopeNamespaces
        self.origins = origins
        var rels: [String: OPCRelationship] = [:]
        for rel in package.relationships(for: partPath) { rels[rel.id] = rels[rel.id] ?? rel }
        self.relationships = rels
    }

    /// Reads a whole story: a header, a note, the text of a shape.
    func blocks(in elements: [SwiftOfficeCore.XMLElement]) throws(OfficeError) -> [WordBlock] {
        var activeComments: [Int] = []
        var seenOverrideNums: Set<Int> = []
        return try blocks(
            in: WordFieldMarkup.numberingPairs(in: elements),
            activeComments: &activeComments,
            seenOverrideNums: &seenOverrideNums
        )
    }

    func blocks(
        in elements: [SwiftOfficeCore.XMLElement],
        activeSDT: WordContentControlInfo? = nil,
        activeComments: inout [Int],
        seenOverrideNums: inout Set<Int>
    ) throws(OfficeError) -> [WordBlock] {
        var blocks: [WordBlock] = []
        var tocTracker: MultiParagraphTOCTracker?
        var pendingMarkers: [SwiftOfficeCore.XMLElement] = []

        for element in elements.flatMap({ Self.unwrappedShallowly($0, inScopeNamespaces: inScopeNamespaces) }) {
            if tocTracker != nil, WordRangeMarkup.classify(element) != nil {
                tocTracker?.elements.append(element)
                try appendDecodedBlock( // Only keeps track of open comments.
                    element, activeSDT: activeSDT, activeComments: &activeComments,
                    seenOverrideNums: &seenOverrideNums, tocTracker: &tocTracker, into: &blocks
                )
                continue
            }
            if var tracker = tocTracker, element.localName == "p" {
                let consumed = Self.consumeMultiParagraphTOC(element, depth: tracker.depth)
                let lineText = Self.visibleTextBeforeTOCClose(element)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !lineText.isEmpty {
                    tracker.cachedLines.append(lineText)
                }
                if consumed.closed {
                    let split = try splitBehindTOC(
                        element, children: consumed.children, activeSDT: activeSDT, comments: activeComments
                    )
                    tracker.elements.append(split?.head ?? element)
                    updateTOCCachedResult(in: &blocks, tracker: tracker, split: split?.id)
                    tocTracker = nil
                    if let split {
                        try appendDecodedBlock(
                            split.tail, activeSDT: activeSDT, split: split.id, activeComments: &activeComments,
                            seenOverrideNums: &seenOverrideNums, tocTracker: &tocTracker, into: &blocks
                        )
                    }
                } else {
                    tracker.elements.append(element)
                    tracker.depth = consumed.newDepth
                    tocTracker = tracker
                }
                continue
            }

            // Anything but a paragraph ends the block; what follows reads as ordinary paragraphs.
            if let interrupted = tocTracker {
                updateTOCCachedResult(in: &blocks, tracker: interrupted)
                tocTracker = nil
            }
            let firstNew = blocks.count
            try appendDecodedBlock(
                element,
                activeSDT: activeSDT,
                activeComments: &activeComments,
                seenOverrideNums: &seenOverrideNums,
                tocTracker: &tocTracker,
                into: &blocks
            )
            if let (_, edge) = WordRangeMarkup.classify(element) {
                if edge == .end, pendingMarkers.isEmpty, let last = blocks.indices.last {
                    blocks[last].attachSourceMarkers(trailing: [element])
                } else {
                    pendingMarkers.append(element)
                }
            } else if blocks.count > firstNew, !pendingMarkers.isEmpty {
                blocks[firstNew].attachSourceMarkers(leading: pendingMarkers)
                pendingMarkers.removeAll()
            }
        }
        if !pendingMarkers.isEmpty, let last = blocks.indices.last {
            blocks[last].attachSourceMarkers(trailing: pendingMarkers)
        }

        if let remaining = tocTracker {
            updateTOCCachedResult(in: &blocks, tracker: remaining)
        }
        return blocks
    }

    private func appendDecodedBlock(
        _ element: SwiftOfficeCore.XMLElement,
        activeSDT: WordContentControlInfo?,
        split: WordSplitParagraph? = nil,
        activeComments: inout [Int],
        seenOverrideNums: inout Set<Int>,
        tocTracker: inout MultiParagraphTOCTracker?,
        into blocks: inout [WordBlock]
    ) throws(OfficeError) {
        switch element.localName {
        case "p":
            var openedTOC: WordUnclosedTOCInfo?
            var segments: [WordParagraphSegment] = []
            let previous = previousParagraph(element, seenOverrideNums: seenOverrideNums)
            var paragraph = try self.paragraph(
                element,
                unclosedTOC: &openedTOC,
                segments: &segments,
                activeComments: &activeComments,
                seenOverrideNums: &seenOverrideNums
            )
            if let activeSDT, paragraph.contentControl == nil {
                paragraph.contentControl = activeSDT
            }
            paragraph.source.value = WordSource(
                [element], original: paragraph, partPath: partPath, origin: origins.next(),
                segments: segments, split: split, previous: previous
            )
            if let opened = openedTOC {
                blocks.append(.paragraph(paragraph))
                tocTracker = MultiParagraphTOCTracker(
                    elements: [element],
                    blockIndex: blocks.count - 1,
                    maxLevel: opened.maxLevel,
                    format: opened.format,
                    depth: opened.depth,
                    cachedLines: opened.firstLine.isEmpty ? [] : [opened.firstLine]
                )
            } else if paragraph.content == [.pageBreak]
                        && element.firstChild(localName: "pPr") == nil
                        && paragraph.contentControl == nil
                        && paragraph.bookmarks.isEmpty
                        && paragraph.commentIDs.isEmpty {
                blocks.append(.pageBreak)
            } else {
                blocks.append(.paragraph(paragraph))
            }
        case "tbl":
            var tbl = try table(
                element,
                activeComments: &activeComments,
                seenOverrideNums: &seenOverrideNums
            )
            if let activeSDT, tbl.contentControl == nil {
                tbl.contentControl = activeSDT
            }
            tbl.source.value = WordSource(
                [element], original: tbl, partPath: partPath, origin: origins.next(), previous: previousTable(element)
            )
            blocks.append(.table(tbl))
        case "sdt":
            let info = parseSDTInfo(element, parent: activeSDT)
            let children = element.firstChild(localName: "sdtContent")?.elementChildren ?? []
            blocks += try self.blocks(
                in: children,
                activeSDT: info,
                activeComments: &activeComments,
                seenOverrideNums: &seenOverrideNums
            )
        case "oMathPara", "oMath":
            let math = makeMath(from: element)
            blocks.append(.paragraph(WordParagraph(content: [.math(math)])))
        case "commentRangeStart":
            try package.meter?.countCommentLinks(activeComments.count)
            if let id = element.attribute(localName: "id").flatMap(Int.init),
               !activeComments.contains(id) {
                activeComments.append(id)
            }
        case "commentRangeEnd":
            if let id = element.attribute(localName: "id").flatMap(Int.init) {
                activeComments.removeAll { $0 == id }
            }
        case "altChunk":
            blocks.append(.preserved(makePreservedElement(from: element)))
        case "customXml", "ins", "moveTo":
            blocks += try self.blocks(
                in: element.elementChildren,
                activeSDT: activeSDT,
                activeComments: &activeComments,
                seenOverrideNums: &seenOverrideNums
            )
        default:
            break
        }
    }

    /// Follows an open table of contents through `paragraph`. Once it is closed, `children` holds the children of
    /// the paragraph up to its end and behind it; a run with the end inside is cut in two.
    private static func consumeMultiParagraphTOC(
        _ paragraph: SwiftOfficeCore.XMLElement,
        depth: Int
    ) -> (newDepth: Int, closed: Bool, children: (head: [SwiftOfficeCore.XMLElement], tail: [SwiftOfficeCore.XMLElement])) {
        var depth = depth
        func scan(_ element: SwiftOfficeCore.XMLElement) {
            if element.localName == "fldChar" {
                switch element.attribute(localName: "fldCharType") {
                case "begin": depth += 1
                case "end": depth -= 1
                default: break
                }
            }
            for child in element.elementChildren where depth > 0 { scan(child) }
        }
        let children = paragraph.elementChildren
        for (index, child) in children.enumerated() where child.localName != "pPr" {
            let before = depth
            scan(child)
            guard depth <= 0 else { continue }
            var (head, tail) = (Array(children[...index]), Array(children[(index + 1)...]))
            depth = before
            let content = child.elementChildren
            if child.localName == "r", let end = content.firstIndex(where: { scan($0); return depth <= 0 }),
               end + 1 < content.count {
                let properties = content.filter { $0.localName == "rPr" }
                head[index].children = content[...end].map { .element($0) }
                var rest = child
                rest.children = (properties + content[(end + 1)...]).map { .element($0) }
                tail.insert(rest, at: 0)
            }
            return (0, true, (head, tail))
        }
        return (depth, false, ([], []))
    }

    /// Cuts the paragraph that ends a table of contents in two when readable content follows in it.
    private func splitBehindTOC(
        _ paragraph: SwiftOfficeCore.XMLElement,
        children: (head: [SwiftOfficeCore.XMLElement], tail: [SwiftOfficeCore.XMLElement]),
        activeSDT: WordContentControlInfo?,
        comments: [Int]
    ) throws(OfficeError) -> (head: SwiftOfficeCore.XMLElement, tail: SwiftOfficeCore.XMLElement, id: WordSplitParagraph)? {
        var state = InlineCollectorState(activeComments: comments)
        try collectInlines(children.tail, link: nil, activeSDT: activeSDT, inDeletion: false, state: &state)
        state.finalizeUnclosedFields()
        guard !WordInline.coalescedTextRuns(state.output).isEmpty else { return nil }
        let properties = paragraph.firstChild(localName: "pPr").map { [$0] } ?? []
        var head = paragraph
        head.children = children.head.map { .element($0) }
        return (head, SwiftOfficeCore.XMLElement(paragraph.name, elements: properties + children.tail), WordSplitParagraph())
    }

    static func visibleTextBeforeTOCClose(_ element: SwiftOfficeCore.XMLElement) -> String {
        var result = ""
        var inInstruction = false
        var stopped = false
        var localDepth = 0

        func walk(_ el: SwiftOfficeCore.XMLElement) {
            guard !stopped else { return }
            switch el.localName {
            case "pPr", "rPr", "del", "moveFrom", "instrText", "delInstrText":
                return
            case "fldChar":
                switch el.attribute(localName: "fldCharType") {
                case "begin":
                    localDepth += 1
                    inInstruction = true
                case "separate":
                    inInstruction = false
                case "end":
                    if localDepth > 0 {
                        localDepth -= 1
                        inInstruction = false
                    } else {
                        stopped = true
                    }
                default:
                    break
                }
            case "t":
                if !inInstruction { result += el.textContent }
            case "tab", "ptab":
                if !inInstruction { result += "\t" }
            default:
                el.elementChildren.forEach(walk)
            }
        }
        walk(element)
        return result
    }

    private func updateTOCCachedResult(
        in blocks: inout [WordBlock],
        tracker: MultiParagraphTOCTracker,
        split: WordSplitParagraph? = nil
    ) {
        guard blocks.indices.contains(tracker.blockIndex),
              case .paragraph(var para) = blocks[tracker.blockIndex] else { return }
        let cached = tracker.cachedLines.joined(separator: "\n")
        if !cached.isEmpty, let idx = para.content.firstIndex(where: {
            if case .field(let field) = $0, case .toc = field.kind { return true }
            return false
        }), case .field(var field) = para.content[idx] {
            field.cachedResult = cached
            para.content[idx] = .field(field)
        }
        let source = para.source.value
        para.source.value = nil
        para.source.value = WordSource(
            tracker.elements, original: para, partPath: partPath, origin: source?.origin ?? origins.next(),
            leading: source?.leading ?? [], segments: source?.segments, split: split, previous: source?.previous
        )
        blocks[tracker.blockIndex] = .paragraph(para)
    }

    /// Resolves `mc:AlternateContent` only when `element` is one, leaving nested ones for the readers
    /// below, so the XML kept for verbatim saves still holds every alternative.
    static func unwrappedShallowly(
        _ element: SwiftOfficeCore.XMLElement,
        inScopeNamespaces: [String: String]
    ) -> [SwiftOfficeCore.XMLElement] {
        element.localName == "AlternateContent"
            ? MarkupCompatibility.unwrap(element, inScopeNamespaces: inScopeNamespaces)
            : [element]
    }

    func parseSDTInfo(
        _ sdt: SwiftOfficeCore.XMLElement,
        parent: WordContentControlInfo?
    ) -> WordContentControlInfo {
        let sdtPr = sdt.firstChild(localName: "sdtPr")
        var info = sdtPr.map(Self.parseSDTProperties) ?? WordContentControlInfo()
        info.source.value = WordContentControlSource(
            properties: sdtPr?.elementChildren ?? [],
            endProperties: sdt.firstChild(localName: "sdtEndPr"),
            original: info,
            parent: parent,
            token: token
        )
        return info
    }

    private static func parseSDTProperties(_ sdtPr: SwiftOfficeCore.XMLElement) -> WordContentControlInfo {
        let id = sdtPr.firstChild(localName: "id")?.intValue ?? 0
        let alias = sdtPr.firstChild(localName: "alias")?.attribute(localName: "val")
        let tag = sdtPr.firstChild(localName: "tag")?.attribute(localName: "val")
        let kind: WordContentControlKind
        if let cb = sdtPr.firstChild(localName: "checkbox") {
            let checkedEl = cb.firstChild(localName: "checked")
            let isChecked = checkedEl.map { WordXML.isOn($0) } ?? false
            kind = .checkbox(isChecked: isChecked)
        } else if let ddl = sdtPr.firstChild(localName: "dropDownList") ?? sdtPr.firstChild(localName: "comboBox") {
            let opts = ddl.children(localName: "listItem").compactMap {
                $0.attribute(localName: "value") ?? $0.attribute(localName: "displayText")
            }
            kind = .dropDownList(options: opts)
        } else if let dateEl = sdtPr.firstChild(localName: "date") {
            let fmt = dateEl.firstChild(localName: "dateFormat")?.attribute(localName: "val")
            kind = .date(format: fmt)
        } else if sdtPr.firstChild(localName: "text") != nil {
            kind = .plainText
        } else {
            kind = .richText
        }
        return WordContentControlInfo(id: id, alias: alias, tag: tag, kind: kind)
    }

    // MARK: - Paragraphs

    func paragraph(_ element: SwiftOfficeCore.XMLElement) throws(OfficeError) -> WordParagraph {
        var ignored: WordUnclosedTOCInfo?
        var comments: [Int] = []
        var seenNums: Set<Int> = []
        var segments: [WordParagraphSegment] = []
        return try paragraph(
            element,
            unclosedTOC: &ignored,
            segments: &segments,
            activeComments: &comments,
            seenOverrideNums: &seenNums
        )
    }

    func paragraph(
        _ element: SwiftOfficeCore.XMLElement,
        unclosedTOC: inout WordUnclosedTOCInfo?,
        segments: inout [WordParagraphSegment],
        activeComments: inout [Int],
        seenOverrideNums: inout Set<Int>
    ) throws(OfficeError) -> WordParagraph {
        let pPr = element.firstChild(localName: "pPr")
        let styleID = pPr?.firstChild(localName: "pStyle")?.attribute(localName: "val")
        var paragraph = WordParagraph(style: styles.paragraphStyle(for: styleID))
        applyParagraphFormatting(pPr, styleID: styleID, to: &paragraph, seenOverrideNums: &seenOverrideNums)

        var foundBookmarks: [String] = []
        var knownBookmarks: Set<String> = ["", "_GoBack"]
        Self.collectBookmarkNames(in: element, into: &foundBookmarks, known: &knownBookmarks)
        paragraph.bookmarks = foundBookmarks
        if let mark = pPr?.firstChild(localName: "rPr"), !mark.elementChildren.isEmpty {
            paragraph.mark.value = WordBoxed(runFormat(mark))
        }

        let initialComments = activeComments
        var state = InlineCollectorState(activeComments: activeComments)
        var (inlineCount, unitCount) = (0, 0)
        let children = element.elementChildren
        for (index, child) in children.enumerated() {
            try collectInlines([child], link: nil, activeSDT: nil, inDeletion: false, state: &state)
            guard state.fieldStack.isEmpty else { continue }
            unitCount += state.output[inlineCount...].reduce(0) { $0 + $1.unitCount }
            inlineCount = state.output.count
            segments.append(WordParagraphSegment(childEnd: index + 1, unitEnd: unitCount))
        }
        activeComments = state.activeComments
        try package.meter?.countCommentLinks(initialComments.count + activeComments.count)

        if !state.fieldStack.isEmpty,
           let outer = state.fieldStack.first,
           let tocField = Self.makeField(
               instruction: outer.instruction,
               cached: "",
               format: outer.firstFormat ?? WordRunFormat()
           ),
           case .toc(let maxLvl) = tocField.kind {
            let firstLine = outer.cachedText.trimmingCharacters(in: .whitespacesAndNewlines)
            unclosedTOC = WordUnclosedTOCInfo(
                maxLevel: maxLvl,
                format: tocField.format,
                depth: state.fieldStack.count,
                firstLine: firstLine
            )
            state.fieldStack.removeAll()
            state.output.append(.field(tocField))
        } else {
            state.finalizeUnclosedFields()
        }
        if (segments.last?.childEnd ?? 0) < children.count {
            unitCount += state.output[inlineCount...].reduce(0) { $0 + $1.unitCount }
            segments.append(WordParagraphSegment(childEnd: children.count, unitEnd: unitCount))
        }

        paragraph.content = WordInline.coalescedTextRuns(state.output)
        let hasTextRun = paragraph.content.contains {
            if case .text = $0 { return true }
            return false
        }
        if !hasTextRun {
            let known = Set(initialComments)
            paragraph.commentIDs = initialComments + activeComments.filter { !known.contains($0) }
            paragraph.readComments = WordReadComments.origin(of: paragraph.commentIDs, readBy: token)
        }
        return paragraph
    }

    /// A paragraph with the properties that a tracked formatting change replaced.
    private func previousParagraph(_ element: SwiftOfficeCore.XMLElement, seenOverrideNums: Set<Int>) -> WordParagraph? {
        guard let change = element.firstChild(localName: "pPr")?.firstChild(localName: "pPrChange") else { return nil }
        let pPr = change.firstChild(localName: "pPr")
        let styleID = pPr?.firstChild(localName: "pStyle")?.attribute(localName: "val")
        var paragraph = WordParagraph(style: styles.paragraphStyle(for: styleID))
        var seen = seenOverrideNums
        applyParagraphFormatting(pPr, styleID: styleID, to: &paragraph, seenOverrideNums: &seen)
        return paragraph
    }

    private func applyParagraphFormatting(
        _ pPr: SwiftOfficeCore.XMLElement?,
        styleID: String?,
        to paragraph: inout WordParagraph,
        seenOverrideNums: inout Set<Int>
    ) {
        if let pPr {
            paragraph.alignment = pPr.firstChild(localName: "jc")?.attribute(localName: "val").flatMap(Self.alignment)
            if let spacing = pPr.firstChild(localName: "spacing") {
                paragraph.spacingBefore = spacing.points("before")
                paragraph.spacingAfter = spacing.points("after")
                let parsedLine = Self.parseLineSpacing(spacing)
                paragraph.lineSpacing = parsedLine.spacing
                paragraph.lineSpacingRule = parsedLine.rule
            }
            if let indent = pPr.firstChild(localName: "ind") {
                paragraph.indentLeft = indent.points("left") ?? indent.points("start")
                paragraph.indentRight = indent.points("right") ?? indent.points("end")
                if let hanging = indent.points("hanging") {
                    paragraph.firstLineIndent = -hanging
                } else {
                    paragraph.firstLineIndent = indent.points("firstLine")
                }
            }
            if let keepsWithNext = pPr.firstChild(localName: "keepNext") {
                paragraph.keepsWithNext = WordXML.isOn(keepsWithNext)
            }
            if let keepsLinesTogether = pPr.firstChild(localName: "keepLines") {
                paragraph.keepsLinesTogether = WordXML.isOn(keepsLinesTogether)
            }
            paragraph.hasWidowControl = pPr.firstChild(localName: "widowControl").map { WordXML.isOn($0) }
            paragraph.hasContextualSpacing = pPr.firstChild(localName: "contextualSpacing").map { WordXML.isOn($0) }
            if let pbBefore = pPr.firstChild(localName: "pageBreakBefore") {
                paragraph.startsNewPage = WordXML.isOn(pbBefore)
            }
            if let shd = pPr.firstChild(localName: "shd") {
                paragraph.shadingColor = theme.resolveColor(shd, valAttribute: "fill", prefix: "fill")
                paragraph.clearsShading = paragraph.shadingColor == nil && shd.attribute(localName: "fill") == "auto"
            }
            if let pBdr = pPr.firstChild(localName: "pBdr") {
                paragraph.borders = Self.parseBordersStatic(pBdr, theme: theme)
            }
            if let tabs = pPr.firstChild(localName: "tabs") {
                paragraph.tabStops = Self.parseTabStops(tabs)
                paragraph.clearedTabStops = Self.parseClearedTabStops(tabs)
            }
            if let bidi = pPr.firstChild(localName: "bidi") {
                paragraph.isRightToLeft = WordXML.isOn(bidi)
            }
        }

        let numPr = pPr?.firstChild(localName: "numPr")
        let direct = numPr?.firstChild(localName: "numId")?.intValue.map {
            ($0, numPr?.firstChild(localName: "ilvl")?.intValue ?? 0)
        }
        if let (numID, styleLevel) = direct ?? styles.numbering(for: styleID), numID != 0 {
            let level = min(max(numPr?.firstChild(localName: "ilvl")?.intValue ?? styleLevel, 0), 8)
            let levelDef = numbering.levelsByNumID[numID]?[level]
            let kind = levelDef?.kind ?? .bullet
            let hasOvr = levelDef?.hasStartOverride == true
            let isFirstOfOverride = hasOvr && seenOverrideNums.insert(numID).inserted
            let customStart = (isFirstOfOverride && (levelDef?.start ?? 1) != 1) ? levelDef?.start : nil
            paragraph.list = WordListItem(
                kind: kind,
                level: level,
                numberingID: numID,
                restartsNumbering: isFirstOfOverride,
                startAt: customStart
            )
        }
    }

    private static func collectBookmarkNames(
        in element: SwiftOfficeCore.XMLElement,
        into list: inout [String],
        known: inout Set<String>
    ) {
        for child in element.elementChildren {
            if child.localName == "bookmarkStart",
               let name = child.attribute(localName: "name"),
               known.insert(name).inserted {
                list.append(name)
            } else if child.localName != "tbl" && child.localName != "txbxContent" {
                collectBookmarkNames(in: child, into: &list, known: &known)
            }
        }
    }
}
