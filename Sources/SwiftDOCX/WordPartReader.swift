import Foundation
import SwiftOfficeCore
import SwiftOfficeRender

// MARK: - WordPartReader (Blocks, Paragraphs & Multi-Paragraph TOC/Comment Tracking)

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

    private struct MultiParagraphTOCTracker {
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
        inScopeNamespaces: [String: String] = [:]
    ) {
        self.package = package
        self.partPath = partPath
        self.limits = limits
        self.theme = theme
        self.styles = styles
        self.numbering = numbering
        self.inScopeNamespaces = inScopeNamespaces
        var rels: [String: OPCRelationship] = [:]
        for rel in package.relationships(for: partPath) { rels[rel.id] = rels[rel.id] ?? rel }
        self.relationships = rels
    }

    func blocks(
        in elements: [SwiftOfficeCore.XMLElement],
        activeSDT: WordContentControlInfo? = nil
    ) throws(OfficeError) -> [WordBlock] {
        var activeComments: [Int] = []
        var seenOverrideNums: Set<Int> = []
        return try blocks(
            in: elements,
            activeSDT: activeSDT,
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
        let unwrappedElements = elements.flatMap {
            MarkupCompatibility.unwrap($0, inScopeNamespaces: inScopeNamespaces)
        }

        for element in unwrappedElements {
            if var tracker = tocTracker, element.localName == "p" {
                let consumed = try consumeMultiParagraphTOC(
                    paragraphElement: element,
                    currentDepth: tracker.depth,
                    activeSDT: activeSDT,
                    activeComments: &activeComments
                )
                let lineText = Self.visibleTextBeforeTOCClose(element)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !lineText.isEmpty {
                    tracker.cachedLines.append(lineText)
                }
                if consumed.closed {
                    updateTOCCachedResult(in: &blocks, tracker: tracker)
                    tocTracker = nil
                    if let trailingParagraph = consumed.trailing {
                        blocks.append(.paragraph(trailingParagraph))
                    }
                } else {
                    tracker.depth = consumed.newDepth
                    tocTracker = tracker
                }
                continue
            }

            try appendDecodedBlock(
                element,
                activeSDT: activeSDT,
                activeComments: &activeComments,
                seenOverrideNums: &seenOverrideNums,
                tocTracker: &tocTracker,
                into: &blocks
            )
        }

        if let remaining = tocTracker {
            updateTOCCachedResult(in: &blocks, tracker: remaining)
        }
        return blocks
    }

    private func appendDecodedBlock(
        _ element: SwiftOfficeCore.XMLElement,
        activeSDT: WordContentControlInfo?,
        activeComments: inout [Int],
        seenOverrideNums: inout Set<Int>,
        tocTracker: inout MultiParagraphTOCTracker?,
        into blocks: inout [WordBlock]
    ) throws(OfficeError) {
        switch element.localName {
        case "p":
            var openedTOC: WordUnclosedTOCInfo?
            var paragraph = try self.paragraph(
                element,
                unclosedTOC: &openedTOC,
                activeComments: &activeComments,
                seenOverrideNums: &seenOverrideNums
            )
            if let activeSDT, paragraph.contentControl == nil {
                paragraph.contentControl = activeSDT
            }
            if let opened = openedTOC {
                blocks.append(.paragraph(paragraph))
                tocTracker = MultiParagraphTOCTracker(
                    blockIndex: blocks.count - 1,
                    maxLevel: opened.maxLevel,
                    format: opened.format,
                    depth: opened.depth,
                    cachedLines: opened.firstLine.isEmpty ? [] : [opened.firstLine]
                )
            } else if paragraph.content == [.pageBreak]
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
            blocks.append(.table(tbl))
        case "sdt":
            let info = Self.parseSDTInfo(element.firstChild(localName: "sdtPr")) ?? activeSDT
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

    private func consumeMultiParagraphTOC(
        paragraphElement: SwiftOfficeCore.XMLElement,
        currentDepth: Int,
        activeSDT: WordContentControlInfo?,
        activeComments: inout [Int]
    ) throws(OfficeError) -> (newDepth: Int, closed: Bool, trailing: WordParagraph?) {
        var depth = currentDepth
        var closed = false
        var elementsAfterClose: [SwiftOfficeCore.XMLElement] = []

        func scan(_ el: SwiftOfficeCore.XMLElement) {
            for child in el.elementChildren where !closed {
                if child.localName == "fldChar" {
                    switch child.attribute(localName: "fldCharType") {
                    case "begin":
                        depth += 1
                    case "end":
                        depth -= 1
                        if depth <= 0 { closed = true }
                    default:
                        break
                    }
                } else {
                    scan(child)
                }
            }
        }

        for topChild in paragraphElement.elementChildren where topChild.localName != "pPr" {
            if closed {
                elementsAfterClose.append(topChild)
            } else {
                scan(topChild)
            }
        }

        if closed, !elementsAfterClose.isEmpty {
            var state = InlineCollectorState(activeComments: activeComments)
            try collectInlines(elementsAfterClose, link: nil, activeSDT: activeSDT, inDeletion: false, state: &state)
            state.finalizeUnclosedFields()
            activeComments = state.activeComments
            let inlines = WordInline.coalescedTextRuns(state.output)
            if !inlines.isEmpty {
                var trailing = WordParagraph(content: inlines)
                trailing.contentControl = activeSDT
                return (0, true, trailing)
            }
        }
        return (depth, closed, nil)
    }

    private static func visibleTextBeforeTOCClose(_ element: SwiftOfficeCore.XMLElement) -> String {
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

    private func updateTOCCachedResult(in blocks: inout [WordBlock], tracker: MultiParagraphTOCTracker) {
        guard blocks.indices.contains(tracker.blockIndex),
              case .paragraph(var para) = blocks[tracker.blockIndex] else { return }
        let cached = tracker.cachedLines.joined(separator: "\n")
        guard !cached.isEmpty else { return }
        for idx in para.content.indices {
            if case .field(var field) = para.content[idx], case .toc = field.kind {
                field.cachedResult = cached
                para.content[idx] = .field(field)
                blocks[tracker.blockIndex] = .paragraph(para)
                return
            }
        }
    }

    static func parseSDTInfo(_ sdtPr: SwiftOfficeCore.XMLElement?) -> WordContentControlInfo? {
        guard let sdtPr else { return WordContentControlInfo() }
        let id = sdtPr.firstChild(localName: "id")?.intValue ?? 0
        let alias = sdtPr.firstChild(localName: "alias")?.attribute(localName: "val")
        let tag = sdtPr.firstChild(localName: "tag")?.attribute(localName: "val")
        let kind: WordSDTKind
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
        return try paragraph(
            element,
            unclosedTOC: &ignored,
            activeComments: &comments,
            seenOverrideNums: &seenNums
        )
    }

    func paragraph(
        _ element: SwiftOfficeCore.XMLElement,
        unclosedTOC: inout WordUnclosedTOCInfo?,
        activeComments: inout [Int],
        seenOverrideNums: inout Set<Int>
    ) throws(OfficeError) -> WordParagraph {
        let pPr = element.firstChild(localName: "pPr")
        let styleID = pPr?.firstChild(localName: "pStyle")?.attribute(localName: "val")
        var paragraph = WordParagraph(style: styles.paragraphStyle(for: styleID))
        applyParagraphFormatting(pPr, styleID: styleID, to: &paragraph, seenOverrideNums: &seenOverrideNums)

        var foundBookmarks: [String] = []
        Self.collectBookmarkNames(in: element, into: &foundBookmarks)
        paragraph.bookmarks = foundBookmarks

        let initialComments = activeComments
        var state = InlineCollectorState(activeComments: activeComments)
        try collectInlines(element.elementChildren, link: nil, activeSDT: nil, inDeletion: false, state: &state)
        activeComments = state.activeComments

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

        paragraph.content = WordInline.coalescedTextRuns(state.output)
        let hasTextRun = paragraph.content.contains {
            if case .text = $0 { return true }
            return false
        }
        if !hasTextRun && !initialComments.isEmpty {
            paragraph.commentIDs = initialComments
        }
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
            if let keepNext = pPr.firstChild(localName: "keepNext") {
                paragraph.keepNext = WordXML.isOn(keepNext)
            }
            if let keepLines = pPr.firstChild(localName: "keepLines") {
                paragraph.keepLines = WordXML.isOn(keepLines)
            }
            if let pbBefore = pPr.firstChild(localName: "pageBreakBefore") {
                paragraph.pageBreakBefore = WordXML.isOn(pbBefore)
            }
            if let shd = pPr.firstChild(localName: "shd") {
                paragraph.shadingColor = theme.resolveColor(shd, valAttribute: "fill", prefix: "fill")
            }
            if let pBdr = pPr.firstChild(localName: "pBdr") {
                paragraph.borders = Self.parseBordersStatic(pBdr, theme: theme)
            }
            if let tabs = pPr.firstChild(localName: "tabs") {
                paragraph.tabStops = parseTabStops(tabs)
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
                restart: isFirstOfOverride,
                startAt: customStart
            )
        }
    }

    private static func collectBookmarkNames(in element: SwiftOfficeCore.XMLElement, into list: inout [String]) {
        for child in element.elementChildren {
            if child.localName == "bookmarkStart",
               let name = child.attribute(localName: "name"),
               !name.isEmpty,
               name != "_GoBack",
               !list.contains(name) {
                list.append(name)
            } else if child.localName != "tbl" && child.localName != "txbxContent" {
                collectBookmarkNames(in: child, into: &list)
            }
        }
    }
}
