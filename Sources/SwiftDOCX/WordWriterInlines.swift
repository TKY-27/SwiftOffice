import Foundation
import SwiftOfficeCore
import SwiftOfficeRender

// MARK: - Blocks, Paragraphs and Multi-Paragraph Comment Span Serialization

extension WordWriter {
    static func buildCommentTracker(for blocks: [WordBlock]) -> WordCommentSpanTracker {
        var tracker = WordCommentSpanTracker()
        scanBlocksForComments(blocks, tracker: &tracker)
        tracker.cursor = 0
        return tracker
    }

    static func scanBlocksForComments(
        _ blocks: [WordBlock],
        tracker: inout WordCommentSpanTracker
    ) {
        for block in blocks {
            switch block {
            case .paragraph(let para):
                let hasText = para.content.contains {
                    if case .text = $0 { return true }
                    return false
                }
                if !hasText {
                    let pos = tracker.nextPosition()
                    for cid in para.commentIDs {
                        if tracker.firstPositionByID[cid] == nil {
                            tracker.firstPositionByID[cid] = pos
                        }
                        tracker.lastPositionByID[cid] = pos
                    }
                }
                scanInlinesForComments(para.content, tracker: &tracker)
            case .table(let tbl):
                for row in tbl.rows {
                    for cell in row.cells {
                        scanBlocksForComments(cell.blocks, tracker: &tracker)
                    }
                }
            case .pageBreak, .preserved:
                break
            }
        }
    }

    private static func scanInlinesForComments(
        _ inlines: [WordInline],
        tracker: inout WordCommentSpanTracker
    ) {
        for inline in inlines {
            switch inline {
            case .text(let run):
                let pos = tracker.nextPosition()
                for cid in run.commentIDs {
                    if tracker.firstPositionByID[cid] == nil {
                        tracker.firstPositionByID[cid] = pos
                    }
                    tracker.lastPositionByID[cid] = pos
                }
            case .revision(let rev):
                scanInlinesForComments(rev.content, tracker: &tracker)
            default:
                break
            }
        }
    }

    mutating func blocks(
        _ blocks: [WordBlock],
        part: String,
        pageTextWidth: Double
    ) throws(OfficeError) -> [SwiftOfficeCore.XMLElement] {
        var comments = Self.buildCommentTracker(for: blocks)
        var elements = try serializeBlocks(
            blocks,
            part: part,
            pageTextWidth: pageTextWidth,
            comments: &comments
        )
        Self.append(comments.takeAwaitedEnds(), to: &elements)
        return elements
    }

    /// Adds markers behind the last block, inside it when it is a paragraph: some stories must end with one.
    static func append(_ markers: [SwiftOfficeCore.XMLElement], to elements: inout [SwiftOfficeCore.XMLElement]) {
        if let last = elements.indices.last, elements[last].localName == "p" {
            markers.forEach { elements[last].append($0) }
        } else {
            elements += markers
        }
    }

    mutating func serializeBlocks(
        _ blocks: [WordBlock],
        part: String,
        pageTextWidth: Double,
        comments: inout WordCommentSpanTracker
    ) throws(OfficeError) -> [SwiftOfficeCore.XMLElement] {
        wrapInContentControls(try serializePieces(blocks, part: part, pageTextWidth: pageTextWidth, comments: &comments))
    }

    /// The elements of blocks, before they are put into their content controls.
    mutating func serializePieces(
        _ blocks: [WordBlock],
        part: String,
        pageTextWidth: Double,
        comments: inout WordCommentSpanTracker
    ) throws(OfficeError) -> [ControlledElements] {
        var pieces: [ControlledElements] = []
        numbering.beginSequence()
        var openSplit: WordSplitParagraph?
        for block in blocks {
            let precedingSplit = openSplit
            openSplit = nil
            switch block {
            case .paragraph(let paragraph):
                let source = paragraph.source.value
                let elements: [SwiftOfficeCore.XMLElement]
                if let unedited = verbatim(source, of: paragraph, blocks: [block], part: part, comments: &comments) {
                    numbering.adopt(paragraph.list)
                    elements = unedited
                } else if let edited = try patched(paragraph, part: part, comments: &comments) {
                    elements = edited
                } else {
                    let ends = comments.takeAwaitedEnds()
                    elements = ends + markers(
                        around: try self.paragraph(paragraph, part: part, comments: &comments), source: source
                    )
                }
                if let split = source?.split {
                    if split === precedingSplit, let last = pieces.indices.last,
                       let end = pieces[last].elements.lastIndex(where: { $0.localName == "p" }) {
                        let tail = elements.flatMap { $0.localName == "p" ? $0.elementChildren : [$0] }
                        for child in tail where child.localName != "pPr" { pieces[last].elements[end].append(child) }
                        continue
                    }
                    openSplit = elements.count > 1 ? split : nil
                }
                pieces.append(ControlledElements(
                    elements, in: paragraph.contentControl, isCopy: source?.origin.isCopy ?? false
                ))
            case .table(let table):
                // Word cannot open a table without a cell.
                guard table.source.value != nil || !table.rows.allSatisfy(\.isUnwritable) else { continue }
                numbering.beginSequence()
                let source = table.source.value
                let elements: [SwiftOfficeCore.XMLElement]
                if let unedited = verbatim(source, of: table, blocks: [block], part: part, comments: &comments) {
                    elements = unedited
                } else {
                    let ends = comments.takeAwaitedEnds()
                    let element = try self.table(table, part: part, pageTextWidth: pageTextWidth, comments: &comments)
                    elements = ends + markers(around: element, source: source)
                }
                pieces.append(ControlledElements(elements, in: table.contentControl, isCopy: source?.origin.isCopy ?? false))
            case .pageBreak:
                numbering.beginSequence()
                pieces.append(ControlledElements([SwiftOfficeCore.XMLElement("w:p", elements: [
                    SwiftOfficeCore.XMLElement("w:r", elements: [
                        SwiftOfficeCore.XMLElement("w:br", [("w:type", "page")])
                    ])
                ])]))
            case .preserved(let node):
                pieces.append(ControlledElements([emitPreservedElement(node, intoPart: part)]))
            }
        }
        return pieces
    }

    private mutating func allocateSDTID(_ preferred: Int, isOwn: Bool) -> Int {
        let isValid = preferred != 0 && Int32(exactly: preferred) != nil && (isOwn || !reservedSDTIDs.contains(preferred))
        if isValid, usedSDTIDs.insert(preferred).inserted {
            return preferred
        }
        while reservedSDTIDs.contains(nextSDTID) || !usedSDTIDs.insert(nextSDTID).inserted {
            nextSDTID += 1
        }
        let allocated = nextSDTID
        nextSDTID += 1
        return allocated
    }

    mutating func wrapSDTElements(
        _ elements: [SwiftOfficeCore.XMLElement],
        info: WordContentControlInfo
    ) -> SwiftOfficeCore.XMLElement {
        let source = info.source.value
        let isAtHome = source.map { $0.token === document.importToken } ?? false
        // An imported control without an ID keeps having none.
        let id = info.id == 0 && isAtHome ? nil : allocateSDTID(info.id, isOwn: isAtHome)
        var properties = Self.contentControlProperties(info, id: id)
        if let source {
            let original = source.original
            properties = WordPropertyPreservation.merged(
                original: isAtHome ? source.properties : adoptedControlProperties(source.properties, from: source.token),
                current: properties,
                baseline: Self.contentControlProperties(original, id: original.id == 0 ? nil : original.id),
                order: WordPropertyPreservation.contentControlOrder
            )
        }
        var endProperties = source?.endProperties
        if let source, let end = endProperties, !isAtHome {
            let properties = adoptedControlProperties(end.elementChildren, from: source.token)
            endProperties = SwiftOfficeCore.XMLElement(end.name, elements: properties)
        }
        return SwiftOfficeCore.XMLElement("w:sdt", elements: [
            SwiftOfficeCore.XMLElement("w:sdtPr", elements: properties)
        ] + (endProperties.map { [$0] } ?? []) + [
            SwiftOfficeCore.XMLElement("w:sdtContent", elements: elements)
        ])
    }

    /// The properties of a control from another document. Its data and the text for an empty control stay there.
    private mutating func adoptedControlProperties(
        _ properties: [SwiftOfficeCore.XMLElement],
        from token: WordImportToken
    ) -> [SwiftOfficeCore.XMLElement] {
        var result: [SwiftOfficeCore.XMLElement] = []
        for var property in WordPropertyPreservation.withoutRevisions(properties)
        where !["dataBinding", "placeholder"].contains(property.localName) && ["w", "w14", "w15"].contains(property.prefix ?? "w") {
            if property.localName == "rPr" {
                property.children = property.elementChildren.compactMap { child in
                    guard child.localName == "rStyle" else { return .element(child) }
                    guard let id = child.attribute(localName: "val"), let adopted = styles.adopt(id, from: token) else { return nil }
                    return .element(SwiftOfficeCore.XMLElement(child.name, [("w:val", adopted)]))
                }
            }
            result.append(property)
        }
        return result
    }

    private static func contentControlProperties(
        _ info: WordContentControlInfo,
        id: Int?
    ) -> [SwiftOfficeCore.XMLElement] {
        var prChildren: [SwiftOfficeCore.XMLElement] = []
        if let alias = info.alias, !alias.isEmpty {
            prChildren.append(SwiftOfficeCore.XMLElement("w:alias", [("w:val", alias)]))
        }
        if let tag = info.tag, !tag.isEmpty {
            prChildren.append(SwiftOfficeCore.XMLElement("w:tag", [("w:val", tag)]))
        }
        if let id { prChildren.append(SwiftOfficeCore.XMLElement("w:id", [("w:val", String(id))])) }

        switch info.kind {
        case .plainText:
            prChildren.append(SwiftOfficeCore.XMLElement("w:text"))
        case .richText:
            break
        case .checkbox(let isChecked):
            prChildren.append(SwiftOfficeCore.XMLElement("w14:checkbox", elements: [
                SwiftOfficeCore.XMLElement("w14:checked", [("w14:val", isChecked ? "1" : "0")]),
                SwiftOfficeCore.XMLElement("w14:checkedState", [("w14:val", "2612"), ("w14:font", "MS Gothic")]),
                SwiftOfficeCore.XMLElement("w14:uncheckedState", [("w14:val", "2610"), ("w14:font", "MS Gothic")])
            ]))
        case .dropDownList(let options):
            prChildren.append(SwiftOfficeCore.XMLElement("w:dropDownList", elements: options.map {
                // Word 16.112 refuses the whole document when an item has no text.
                SwiftOfficeCore.XMLElement("w:listItem", [("w:displayText", $0.isEmpty ? " " : $0), ("w:value", $0)])
            }))
        case .date(let fmt):
            let dateChildren = fmt.map { [SwiftOfficeCore.XMLElement("w:dateFormat", [("w:val", $0)])] } ?? []
            prChildren.append(SwiftOfficeCore.XMLElement("w:date", elements: dateChildren))
        }
        return prChildren
    }

    private mutating func paragraph(
        _ paragraph: WordParagraph,
        part: String,
        comments: inout WordCommentSpanTracker
    ) throws(OfficeError) -> SwiftOfficeCore.XMLElement {
        let properties = paragraphProperties(paragraph)
        var children: [SwiftOfficeCore.XMLElement] = properties.isEmpty
            ? []
            : [SwiftOfficeCore.XMLElement("w:pPr", elements: properties)]

        var activeBookmarkIDs: [String] = []
        for bm in paragraph.bookmarks where !bm.isEmpty {
            let idStr = String(bookmarkID)
            bookmarkID += 1
            activeBookmarkIDs.append(idStr)
            children.append(SwiftOfficeCore.XMLElement("w:bookmarkStart", [("w:id", idStr), ("w:name", bm)]))
        }

        let hasText = paragraph.content.contains {
            if case .text = $0 { return true }
            return false
        }
        var emptyPos: Int?
        if !hasText {
            let pos = comments.nextPosition()
            emptyPos = pos
            for cid in comments.startsAt(pos, candidateIDs: paragraph.commentIDs) {
                children.append(SwiftOfficeCore.XMLElement("w:commentRangeStart", [("w:id", String(cid))]))
            }
        }

        // Per `wml.xsd` `EG_BlockLevelElts`, display `<m:oMathPara>` is always wrapped inside `<w:p>`.
        children += try serializeInlines(
            paragraph.content,
            part: part,
            inDeletion: false,
            comments: &comments
        )

        if let emptyPos {
            for cid in comments.endsAt(emptyPos, candidateIDs: paragraph.commentIDs) {
                children.append(SwiftOfficeCore.XMLElement("w:commentRangeEnd", [("w:id", String(cid))]))
            }
        }

        for idStr in activeBookmarkIDs.reversed() {
            children.append(SwiftOfficeCore.XMLElement("w:bookmarkEnd", [("w:id", idStr)]))
        }
        var element = SwiftOfficeCore.XMLElement("w:p", elements: children)
        element.attributes = sourceAttributes(paragraph.source.value)
        return element
    }

    mutating func paragraphProperties(_ paragraph: WordParagraph) -> [SwiftOfficeCore.XMLElement] {
        let original = paragraph.source.value?.original
        let sourceStyle = paragraph.source.value?.properties("pPr").first { $0.localName == "pStyle" }
        var current: [SwiftOfficeCore.XMLElement] = []
        var baseline: [SwiftOfficeCore.XMLElement] = []

        // Leaving `pStyle` out of both lists keeps the source ID, which `style` may only approximate:
        // a style based on Heading 1 reads as `.heading(1)`.
        let isAtHome = paragraph.source.value.map { $0.token === document.importToken } ?? false
        let keepsStyleID = original?.style == paragraph.style
            && (isAtHome || sourceStyle == nil)
        if !keepsStyleID {
            baseline.append(contentsOf: sourceStyle.map { [$0] } ?? [])
            if let styleID = styleID(of: paragraph, sourceID: sourceStyle?.attribute(localName: "val")) {
                current.append(SwiftOfficeCore.XMLElement("w:pStyle", [("w:val", styleID)]))
            }
        }
        if let numbering = numberingChange(for: paragraph) {
            current += numbering.current
            baseline += numbering.baseline
        }
        current += modeledParagraphProperties(paragraph)
        guard let original else { return WordPropertyPreservation.sorted(current) }
        baseline += modeledParagraphProperties(original)
        let merged = WordPropertyPreservation.mergedParagraphProperties(
            current: current, baseline: baseline, paragraph: paragraph
        )
        if let token = document.importToken, paragraph.source.value?.token === token { return merged }
        // The headers and footers of a section in a content control stay behind in the other document.
        // `w:cnfStyle` without `w:val` comes from a Strict document. Word works it out again.
        let taken = merged.filter { $0.localName != "cnfStyle" || $0.attribute(localName: "val") != nil }.map { property in
            var copy = property
            if property.localName == "sectPr" {
                copy.children = property.elementChildren.filter { !$0.localName.hasSuffix("erReference") }.map { .element($0) }
            }
            return copy
        }
        // Tracked changes that come along from another document must not repeat IDs of this one.
        return document.importToken == nil ? WordPropertyPreservation.withoutRevisions(taken) : taken.map { withNewIdentifiers($0) }
    }

    private mutating func styleID(of paragraph: WordParagraph, sourceID: String?) -> String? {
        guard let source = paragraph.source.value, source.token !== document.importToken else {
            return styles.id(for: paragraph.style)
        }
        if source.original.style == paragraph.style, let sourceID, let id = styles.adopt(sourceID, from: source.token) {
            return id
        }
        if let id = styles.id(for: paragraph.style) { return id }
        guard case .custom(let id) = paragraph.style else { return nil }
        return styles.adopt(id, from: source.token)
    }

    /// `w:numPr` to write and to replace, or `nil` when the paragraph's own numbering markup still holds.
    private mutating func numberingChange(
        for paragraph: WordParagraph
    ) -> (current: [SwiftOfficeCore.XMLElement], baseline: [SwiftOfficeCore.XMLElement])? {
        let source = paragraph.source.value
        let sourceNumPr = source?.properties("pPr").filter { $0.localName == "numPr" } ?? []
        if let source, source.token === document.importToken, source.original.list == paragraph.list {
            numbering.adopt(paragraph.list)
            return nil
        }
        func numPr(level: Int, numID: Int) -> SwiftOfficeCore.XMLElement {
            SwiftOfficeCore.XMLElement("w:numPr", elements: [
                SwiftOfficeCore.XMLElement("w:ilvl", [("w:val", String(level))]),
                SwiftOfficeCore.XMLElement("w:numId", [("w:val", String(numID))])
            ])
        }
        guard let list = paragraph.list else {
            numbering.beginSequence()
            // Only an explicit `numId` 0 takes a paragraph out of a list its style puts it in.
            let current = source?.original.list == nil ? [] : [numPr(level: 0, numID: 0)]
            return (current, sourceNumPr)
        }
        return ([numPr(level: min(max(list.level, 0), 8), numID: numbering.numID(for: list))], sourceNumPr)
    }

    func modeledParagraphProperties(_ paragraph: WordParagraph) -> [SwiftOfficeCore.XMLElement] {
        var properties: [SwiftOfficeCore.XMLElement] = []
        Self.appendToggle("w:keepNext", paragraph.keepsWithNext, to: &properties)
        Self.appendToggle("w:keepLines", paragraph.keepsLinesTogether, to: &properties)
        Self.appendToggle("w:widowControl", paragraph.hasWidowControl, to: &properties)
        Self.appendToggle("w:contextualSpacing", paragraph.hasContextualSpacing, to: &properties)
        Self.appendToggle("w:pageBreakBefore", paragraph.startsNewPage, to: &properties)
        if let borders = paragraph.borders,
           let bdrEl = serializeBorders(name: "w:pBdr", borders: borders, includeInside: false) {
            properties.append(bdrEl)
        }
        if let shd = paragraph.shadingColor.flatMap(\.hexString) {
            properties.append(SwiftOfficeCore.XMLElement(
                "w:shd",
                [("w:val", "clear"), ("w:color", "auto"), ("w:fill", shd)]
            ))
        } else if paragraph.clearsShading {
            properties.append(SwiftOfficeCore.XMLElement("w:shd", [("w:val", "clear"), ("w:fill", "auto")]))
        }
        if !paragraph.tabStops.isEmpty || !paragraph.clearedTabStops.isEmpty {
            var tabs = paragraph.clearedTabStops.map {
                SwiftOfficeCore.XMLElement("w:tab", [("w:val", "clear"), ("w:pos", WordXML.twips($0))])
            }
            tabs += paragraph.tabStops.map { stop -> SwiftOfficeCore.XMLElement in
                var attrs = [("w:val", stop.alignment.rawValue), ("w:pos", WordXML.twips(stop.position))]
                if stop.leader != .none {
                    attrs.append(("w:leader", stop.leader.rawValue))
                }
                return SwiftOfficeCore.XMLElement("w:tab", attrs)
            }
            properties.append(SwiftOfficeCore.XMLElement("w:tabs", elements: tabs))
        }
        Self.appendToggle("w:bidi", paragraph.isRightToLeft, to: &properties)
        appendSpacingAndIndentProperties(paragraph, into: &properties)
        return properties
    }

    /// `nil` leaves the toggle to the style; `false` is written out because it overrides one.
    static func appendToggle(_ name: String, _ value: Bool?, to properties: inout [SwiftOfficeCore.XMLElement]) {
        guard let value else { return }
        properties.append(SwiftOfficeCore.XMLElement(name, value ? [] : [("w:val", "0")]))
    }

    private func appendSpacingAndIndentProperties(
        _ paragraph: WordParagraph,
        into properties: inout [SwiftOfficeCore.XMLElement]
    ) {
        var spacing: [(String, String)] = []
        if let before = paragraph.spacingBefore { spacing.append(("w:before", WordXML.twips(before))) }
        if let after = paragraph.spacingAfter { spacing.append(("w:after", WordXML.twips(after))) }
        if let line = paragraph.lineSpacing, line > 0 {
            switch paragraph.lineSpacingRule ?? .multiple {
            case .multiple:
                spacing += [("w:line", String(WordXML.integer(line * 240))), ("w:lineRule", "auto")]
            case .exact:
                spacing += [("w:line", WordXML.twips(line)), ("w:lineRule", "exact")]
            case .atLeast:
                spacing += [("w:line", WordXML.twips(line)), ("w:lineRule", "atLeast")]
            }
        }
        if !spacing.isEmpty { properties.append(SwiftOfficeCore.XMLElement("w:spacing", spacing)) }

        var indent: [(String, String)] = []
        if let left = paragraph.indentLeft { indent.append(("w:left", WordXML.twips(left))) }
        if let right = paragraph.indentRight { indent.append(("w:right", WordXML.twips(right))) }
        if let first = paragraph.firstLineIndent {
            indent.append(
                first < 0 ? ("w:hanging", WordXML.twips(-first)) : ("w:firstLine", WordXML.twips(first))
            )
        }
        if !indent.isEmpty { properties.append(SwiftOfficeCore.XMLElement("w:ind", indent)) }

        if let alignment = paragraph.alignment {
            let value = alignment == .justified ? "both" : alignment.rawValue
            properties.append(SwiftOfficeCore.XMLElement("w:jc", [("w:val", value)]))
        }
    }
}

// MARK: - Inlines, Runs, Hyperlinks, Fields, Ruby and Scoped Relationship Remapping

extension WordWriter {
    mutating func serializeInlines(
        _ content: [WordInline],
        part: String,
        inDeletion: Bool,
        comments: inout WordCommentSpanTracker
    ) throws(OfficeError) -> [SwiftOfficeCore.XMLElement] {
        var children: [SwiftOfficeCore.XMLElement] = []
        var index = content.startIndex

        while index < content.endIndex {
            if case .text(let run) = content[index], let link = run.hyperlink {
                var runs: [SwiftOfficeCore.XMLElement] = []
                while index < content.endIndex, case .text(let linked) = content[index], linked.hyperlink == link {
                    let pos = comments.nextPosition()
                    for cid in comments.startsAt(pos, candidateIDs: linked.commentIDs) {
                        runs.append(SwiftOfficeCore.XMLElement("w:commentRangeStart", [("w:id", String(cid))]))
                    }
                    runs += textRuns(linked, hyperlink: true, inDeletion: inDeletion)
                    for cid in comments.endsAt(pos, candidateIDs: linked.commentIDs) {
                        runs.append(SwiftOfficeCore.XMLElement("w:commentRangeEnd", [("w:id", String(cid))]))
                    }
                    index += 1
                }
                children.append(hyperlink(link, runs: runs, part: part))
                continue
            }

            if case .text(let run) = content[index], run.hyperlink == nil, let sdt = run.contentControl {
                var sdtRuns: [SwiftOfficeCore.XMLElement] = []
                while index < content.endIndex,
                      case .text(let grouped) = content[index],
                      grouped.hyperlink == nil,
                      grouped.contentControl == sdt,
                      grouped.contentControl?.source.value === sdt.source.value {
                    let pos = comments.nextPosition()
                    for cid in comments.startsAt(pos, candidateIDs: grouped.commentIDs) {
                        sdtRuns.append(SwiftOfficeCore.XMLElement("w:commentRangeStart", [("w:id", String(cid))]))
                    }
                    sdtRuns += textRuns(grouped, hyperlink: false, inDeletion: inDeletion)
                    for cid in comments.endsAt(pos, candidateIDs: grouped.commentIDs) {
                        sdtRuns.append(SwiftOfficeCore.XMLElement("w:commentRangeEnd", [("w:id", String(cid))]))
                    }
                    index += 1
                }
                if !sdtRuns.isEmpty {
                    children.append(wrapSDTElements(sdtRuns, info: sdt))
                }
                continue
            }

            try appendSingleInline(
                content[index],
                part: part,
                inDeletion: inDeletion,
                comments: &comments,
                into: &children
            )
            index += 1
        }
        return children
    }

    private static func noteAttributes(_ reference: WordReference) -> [(String, String)] {
        (reference.hasOwnMark.value == true ? [("w:customMarkFollows", "1")] : []) + [("w:id", String(reference.id))]
    }

    private mutating func appendSingleInline(
        _ inline: WordInline,
        part: String,
        inDeletion: Bool,
        comments: inout WordCommentSpanTracker,
        into children: inout [SwiftOfficeCore.XMLElement]
    ) throws(OfficeError) {
        switch inline {
        case .text(let run):
            let pos = comments.nextPosition()
            for cid in comments.startsAt(pos, candidateIDs: run.commentIDs) {
                children.append(SwiftOfficeCore.XMLElement("w:commentRangeStart", [("w:id", String(cid))]))
            }
            children += textRuns(run, hyperlink: false, inDeletion: inDeletion)
            for cid in comments.endsAt(pos, candidateIDs: run.commentIDs) {
                children.append(SwiftOfficeCore.XMLElement("w:commentRangeEnd", [("w:id", String(cid))]))
            }
        case .tab:
            children.append(SwiftOfficeCore.XMLElement("w:r", elements: [SwiftOfficeCore.XMLElement("w:tab")]))
        case .lineBreak:
            children.append(SwiftOfficeCore.XMLElement("w:r", elements: [SwiftOfficeCore.XMLElement("w:br")]))
        case .pageBreak:
            children.append(SwiftOfficeCore.XMLElement("w:r", elements: [
                SwiftOfficeCore.XMLElement("w:br", [("w:type", "page")])
            ]))
        case .columnBreak:
            children.append(SwiftOfficeCore.XMLElement("w:r", elements: [
                SwiftOfficeCore.XMLElement("w:br", [("w:type", "column")])
            ]))
        case .image(let image):
            let elements = verbatim(image.source.value, of: image, blocks: [], part: part, comments: &comments)
            var edited = elements == nil ? patchedSource(of: image, part: part) : nil
            let alternative = edited == nil ? nil : patchedAlternative(to: image, part: part)
            if elements == nil, edited == nil { edited = [try drawing(image, part: part)] }
            children.append(drawingRun(elements, edited: edited, alternative: alternative, source: image.source.value, part: part))
        case .field(let field):
            children += fieldRuns(field)
        case .ruby(let ruby):
            children.append(rubyElement(ruby))
        case .footnoteReference(let reference):
            let refStyle = styles.noteReferenceID(kind: "footnote")
            children.append(SwiftOfficeCore.XMLElement("w:r", elements: [
                SwiftOfficeCore.XMLElement("w:rPr", elements: [
                    SwiftOfficeCore.XMLElement("w:rStyle", [("w:val", refStyle)])
                ]),
                SwiftOfficeCore.XMLElement("w:footnoteReference", Self.noteAttributes(reference))
            ]))
        case .endnoteReference(let reference):
            let refStyle = styles.noteReferenceID(kind: "endnote")
            children.append(SwiftOfficeCore.XMLElement("w:r", elements: [
                SwiftOfficeCore.XMLElement("w:rPr", elements: [
                    SwiftOfficeCore.XMLElement("w:rStyle", [("w:val", refStyle)])
                ]),
                SwiftOfficeCore.XMLElement("w:endnoteReference", Self.noteAttributes(reference))
            ]))
        case .commentReference(let reference):
            let idStr = String(reference.id)
            if !comments.hasSpan(for: reference.id) {
                children.append(SwiftOfficeCore.XMLElement("w:commentRangeStart", [("w:id", idStr)]))
                children.append(SwiftOfficeCore.XMLElement("w:commentRangeEnd", [("w:id", idStr)]))
            }
            children.append(SwiftOfficeCore.XMLElement("w:r", elements: [
                SwiftOfficeCore.XMLElement("w:commentReference", [("w:id", idStr)])
            ]))
        case .revision(let rev):
            let isFree = (1...Int(Int32.max)).contains(rev.id) && usedRevisionIDs.insert(rev.id).inserted
            let idVal = isFree ? rev.id : { defer { revisionID += 1 }; return revisionID }()
            var attrs = [("w:id", String(idVal)), ("w:author", rev.author.isEmpty ? "Author" : rev.author)]
            if let timestamp = rev.timestamp { attrs.append(("w:date", timestamp.text)) }
            let tag = rev.type == .insertion ? "w:ins" : "w:del"
            let inner = try serializeInlines(
                rev.content,
                part: part,
                inDeletion: rev.type == .deletion,
                comments: &comments
            )
            children += trackedChange(tag, attrs, around: inner)
        case .shape(let shape):
            let elements = verbatim(shape.source.value, of: shape, blocks: [], part: part, comments: &comments)
            var edited = elements == nil ? try patchedSource(of: shape, part: part) : nil
            if elements == nil, edited == nil { edited = [try shapeDrawing(shape, part: part)] }
            children.append(drawingRun(elements, edited: edited, source: shape.source.value, part: part))
        case .chart(let chart):
            let elements = verbatim(chart.source.value, of: chart, blocks: [], part: part, comments: &comments)
            var edited = elements == nil ? try patchedSource(of: chart, part: part) : nil
            if elements == nil, edited == nil { edited = [try chartDrawing(chart, part: part)] }
            children.append(drawingRun(elements, edited: edited, source: chart.source.value, part: part))
        case .math(let math):
            children.append(emitMathElement(math, intoPart: part))
        case .preserved(let node):
            let remapped = emitPreservedElement(node, intoPart: part)
            if ["drawing", "pict", "object"].contains(remapped.localName) {
                children.append(SwiftOfficeCore.XMLElement("w:r", elements: [remapped]))
            } else {
                children.append(remapped)
            }
        }
    }

    /// A tracked change cannot hold a link, so the link holds the change. Deleted text has element names of its own.
    private mutating func trackedChange(
        _ tag: String, _ attributes: [(String, String)], around content: [SwiftOfficeCore.XMLElement]
    ) -> [SwiftOfficeCore.XMLElement] {
        func deleted(_ element: SwiftOfficeCore.XMLElement) -> SwiftOfficeCore.XMLElement {
            guard element.prefix == "w", element.localName != "txbxContent" else { return element }
            var copy = element
            if element.name == "w:t" { copy.name = "w:delText" }
            if element.name == "w:instrText" { copy.name = "w:delInstrText" }
            copy.children = element.children.map { if case .element(let child) = $0 { .element(deleted(child)) } else { $0 } }
            return copy
        }
        var result: [SwiftOfficeCore.XMLElement] = []
        var isFirst = true
        func change(_ elements: [SwiftOfficeCore.XMLElement]) -> SwiftOfficeCore.XMLElement {
            var attributes = attributes
            if !isFirst {
                attributes[0].1 = String(revisionID)
                revisionID += 1
            }
            isFirst = false
            return SwiftOfficeCore.XMLElement(tag, attributes, elements: tag == "w:del" ? elements.map(deleted) : elements)
        }
        var open: [SwiftOfficeCore.XMLElement] = []
        for element in content {
            guard element.localName == "hyperlink" else {
                open.append(element)
                continue
            }
            if !open.isEmpty { result.append(change(open)) }
            open = []
            var link = element
            link.children = [.element(change(element.elementChildren))]
            result.append(link)
        }
        return open.isEmpty && !result.isEmpty ? result : result + [change(open)]
    }

    private mutating func emitMathElement(
        _ math: WordMath,
        intoPart part: String
    ) -> SwiftOfficeCore.XMLElement {
        if let preserved = math.preservedElement,
           WordMathCodec.extractText(from: preserved.xml) == math.text {
            if math.isDisplay && preserved.xml.localName != "oMathPara" {
                let remapped = emitPreservedElement(preserved, intoPart: part)
                return SwiftOfficeCore.XMLElement("m:oMathPara", elements: [remapped])
            }
            return emitPreservedElement(preserved, intoPart: part)
        }
        return WordMathCodec.buildOMMLElement(for: math)
    }

    mutating func emitPreservedElement(
        _ node: WordPreservedElement,
        intoPart part: String
    ) -> SwiftOfficeCore.XMLElement {
        // The identifiers of a copy, or of content from another document, may be in use here.
        let isAtHome = node.origin.value.map { !$0.isCopy && $0.token === document.importToken } ?? true
        var xml = isAtHome ? node.xml : withNewIdentifiers(node.xml)
        guard !node.relationships.isEmpty else { return xml }
        // A rebuilt document, or another one, has none of the parts that the element shows.
        let missing = node.relationships.filter { !$0.isExternal && !package.hasPart($0.target) }
        if !missing.isEmpty { xml = Self.removingReferences(to: Set(missing.map(\.oldId)), from: xml, parentScope: [:]) }
        var idMap: [String: String] = [:]
        for rel in node.relationships where rel.isExternal || package.hasPart(rel.target) {
            let key = WordRelationshipKey(part: part, sourceID: rel.oldId, type: rel.type, target: rel.target)
            if let known = preservedRelationshipIDs[key] {
                if known != rel.oldId { idMap[rel.oldId] = known }
                continue
            }
            if !rel.isExternal { protectPartAndDependencies(rel.target) }
            let newID = package.addRelationship(
                from: part,
                type: rel.type,
                target: rel.isExternal ? rel.target : OPCPackage.relativeTarget(to: rel.target, from: part),
                isExternal: rel.isExternal,
                preferredId: rel.oldId
            )
            preservedRelationshipIDs[key] = newID
            if newID != rel.oldId { idMap[rel.oldId] = newID }
        }
        guard !idMap.isEmpty else { return xml }
        return Self.remapRelationshipAttributes(in: xml, using: idMap, parentScope: [:])
    }

    /// Removes headers, footers, pictures and objects whose relationship is gone. Word cannot open a file that names it.
    private static func removingReferences(
        to missing: Set<String>, from element: SwiftOfficeCore.XMLElement, parentScope: [String: String]
    ) -> SwiftOfficeCore.XMLElement {
        let owners: Set<String> = ["headerReference", "footerReference", "drawing", "pict", "object", "altChunk", "subDoc"]
        func names(_ element: SwiftOfficeCore.XMLElement, _ parentScope: [String: String]) -> Bool {
            let scope = MarkupCompatibility.collectNamespaces(on: element, inheriting: parentScope)
            return element.attributes.contains {
                missing.contains($0.value) && WordXML.isRelationshipAttribute($0, inScopeNamespaces: scope)
            } || element.elementChildren.contains { names($0, scope) }
        }
        var copy = element
        let scope = MarkupCompatibility.collectNamespaces(on: copy, inheriting: parentScope)
        copy.children = copy.children.compactMap { child in
            guard case .element(let inner) = child else { return child }
            if owners.contains(inner.localName) { return names(inner, scope) ? nil : child }
            return .element(removingReferences(to: missing, from: inner, parentScope: scope))
        }
        return copy
    }

    /// Remaps only attributes in the OPC relationships (`r:*`) or Office (`o:relid`) namespaces,
    /// never arbitrary attributes like `w:val="rId1"` or `w:id`.
    static func remapRelationshipAttributes(
        in element: SwiftOfficeCore.XMLElement,
        using idMap: [String: String],
        parentScope: [String: String]
    ) -> SwiftOfficeCore.XMLElement {
        var copy = element
        let localScope = MarkupCompatibility.collectNamespaces(on: copy, inheriting: parentScope)
        for idx in copy.attributes.indices {
            if WordXML.isRelationshipAttribute(copy.attributes[idx], inScopeNamespaces: localScope),
               let mapped = idMap[copy.attributes[idx].value] {
                copy.attributes[idx].value = mapped
            }
        }
        for idx in copy.children.indices {
            if case .element(let child) = copy.children[idx] {
                copy.children[idx] = .element(
                    remapRelationshipAttributes(in: child, using: idMap, parentScope: localScope)
                )
            }
        }
        return copy
    }

    private mutating func fieldRuns(_ field: WordField) -> [SwiftOfficeCore.XMLElement] {
        let rPr = runProperties(field.format, hyperlink: false)
        let rPrList = rPr.map { [$0] } ?? []
        func run(_ content: SwiftOfficeCore.XMLElement) -> SwiftOfficeCore.XMLElement {
            SwiftOfficeCore.XMLElement("w:r", elements: rPrList + [content])
        }
        func character(_ type: String) -> SwiftOfficeCore.XMLElement {
            run(SwiftOfficeCore.XMLElement("w:fldChar", [("w:fldCharType", type)]))
        }
        let source = field.currentSource
        var elements = source?.code ?? [
            character("begin"),
            run(SwiftOfficeCore.XMLElement("w:instrText", [("xml:space", "preserve")], text: " \(field.instructionText) "))
        ]
        let isSimple = elements.first?.localName == "fldSimple"
        if !isSimple {
            if let source, source.token !== document.importToken || source.format != field.format {
                // Word gives a new result the look of the instruction.
                elements = elements.flatMap(\.elementChildren).filter { ["fldChar", "instrText"].contains($0.localName) }.map(run)
            }
            let last = elements.last?.elementChildren.last
            if last?.attribute(localName: "fldCharType") != "separate" { elements.append(character("separate")) }
        }

        if case .toc(let maxLvl) = field.kind, field.cachedResult == nil, !tocEntries.isEmpty {
            let matching = tocEntries.filter { $0.level <= maxLvl }
            let hlinkRPr = runProperties(field.format, hyperlink: true).map { [$0] } ?? []
            for (idx, item) in matching.enumerated() {
                if idx > 0 {
                    elements.append(SwiftOfficeCore.XMLElement("w:r", elements: [SwiftOfficeCore.XMLElement("w:br")]))
                }
                let linkRun = SwiftOfficeCore.XMLElement("w:r", elements: hlinkRPr + [
                    SwiftOfficeCore.XMLElement("w:t", [("xml:space", "preserve")], text: item.title)
                ])
                elements.append(SwiftOfficeCore.XMLElement(
                    "w:hyperlink",
                    [("w:anchor", item.anchor), ("w:history", "1")],
                    elements: [linkRun]
                ))
            }
        } else {
            let cached = field.cachedResult ?? field.evaluatedText()
            elements += textRuns(WordRun(cached, format: field.format), hyperlink: false, inDeletion: false)
        }
        guard !isSimple else {
            var simple = elements[0]
            simple.children += elements.dropFirst().map { .element($0) }
            return [simple]
        }
        elements.append(character("end"))
        return elements
    }

    private mutating func rubyElement(_ ruby: WordRuby) -> SwiftOfficeCore.XMLElement {
        let baseSize = ruby.format.fontSize ?? 11
        let rtSize = ruby.phoneticFontSize ?? max(5, (baseSize * 0.5).rounded())
        var rtFmt = ruby.format
        rtFmt.fontSize = rtSize
        let baseRPr = runProperties(ruby.format, hyperlink: false).map { [$0] } ?? []
        let rtRPr = runProperties(rtFmt, hyperlink: false).map { [$0] } ?? []
        let rubyNode = SwiftOfficeCore.XMLElement("w:ruby", elements: [
            SwiftOfficeCore.XMLElement("w:rubyPr", elements: [
                SwiftOfficeCore.XMLElement("w:rubyAlign", [("w:val", "center")]),
                SwiftOfficeCore.XMLElement("w:hps", [("w:val", String(WordXML.integer(rtSize * 2)))]),
                SwiftOfficeCore.XMLElement("w:hpsRaise", [("w:val", String(WordXML.integer(baseSize * 2)))]),
                SwiftOfficeCore.XMLElement("w:hpsBaseText", [("w:val", String(WordXML.integer(baseSize * 2)))]),
                SwiftOfficeCore.XMLElement("w:lid", [("w:val", "ja-JP")])
            ]),
            SwiftOfficeCore.XMLElement("w:rt", elements: [
                SwiftOfficeCore.XMLElement("w:r", elements: rtRPr + [
                    SwiftOfficeCore.XMLElement("w:t", [("xml:space", "preserve")], text: ruby.phonetic)
                ])
            ]),
            SwiftOfficeCore.XMLElement("w:rubyBase", elements: [
                SwiftOfficeCore.XMLElement("w:r", elements: baseRPr + [
                    SwiftOfficeCore.XMLElement("w:t", [("xml:space", "preserve")], text: ruby.base)
                ])
            ])
        ])
        return SwiftOfficeCore.XMLElement("w:r", elements: [rubyNode])
    }

    private mutating func hyperlink(
        _ link: String,
        runs: [SwiftOfficeCore.XMLElement],
        part: String
    ) -> SwiftOfficeCore.XMLElement {
        if link.hasPrefix("#") {
            return SwiftOfficeCore.XMLElement(
                "w:hyperlink",
                [("w:anchor", String(link.dropFirst())), ("w:history", "1")],
                elements: runs
            )
        }
        // Word keeps the fragment in `w:anchor`.
        let parts = link.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)
        let target = parts[0].isEmpty ? link : String(parts[0])
        let fragment = parts.count > 1 && !parts[0].isEmpty ? String(parts[1]) : ""
        // Runs linking to one address share a relationship.
        let key = WordRelationshipKey(part: part, sourceID: "", type: OPCRelationshipTypes.hyperlink, target: target)
        let id = preservedRelationshipIDs[key] ?? package.addRelationship(
            from: part, type: OPCRelationshipTypes.hyperlink, target: target, isExternal: true
        )
        preservedRelationshipIDs[key] = id
        var attributes = [("r:id", id)]
        if !fragment.isEmpty { attributes.append(("w:anchor", fragment)) }
        return SwiftOfficeCore.XMLElement("w:hyperlink", attributes + [("w:history", "1")], elements: runs)
    }

    /// One `w:r` per text segment; tabs and line ends in run text become `w:tab` and `w:br`.
    mutating func textRuns(
        _ run: WordRun,
        hyperlink: Bool,
        inDeletion: Bool
    ) -> [SwiftOfficeCore.XMLElement] {
        let properties = runProperties(run.format, hyperlink: hyperlink)
        let textTag = inDeletion ? "w:delText" : "w:t"
        var content: [SwiftOfficeCore.XMLElement] = []
        var segment = ""
        func flush() {
            guard !segment.isEmpty else { return }
            content.append(SwiftOfficeCore.XMLElement(textTag, [("xml:space", "preserve")], text: segment))
            segment = ""
        }
        for character in run.text {
            switch character {
            case "\t":
                flush()
                content.append(SwiftOfficeCore.XMLElement("w:tab"))
            case "\n", "\r\n", "\r", "\u{B}", "\u{C}":
                flush()
                content.append(SwiftOfficeCore.XMLElement("w:br"))
            default:
                segment.append(character)
            }
        }
        flush()
        guard !content.isEmpty else { return [] }
        return [SwiftOfficeCore.XMLElement("w:r", elements: (properties.map { [$0] } ?? []) + content)]
    }

    mutating func runProperties(
        _ format: WordRunFormat,
        hyperlink: Bool
    ) -> SwiftOfficeCore.XMLElement? {
        var properties: [SwiftOfficeCore.XMLElement]
        if let source = format.source.value {
            // Tracked formatting names authors; it stays behind when content moves to a new document.
            let original = document.importToken == nil
                ? WordPropertyPreservation.withoutRevisions(source.properties) : source.properties
            if source.original == format, source.isHyperlink == hyperlink {
                properties = WordPropertyPreservation.sorted(original, order: WordPropertyPreservation.runOrder)
            } else {
                properties = WordPropertyPreservation.merged(
                    original: original,
                    current: modeledRunProperties(format, hyperlink: hyperlink),
                    baseline: modeledRunProperties(source.original, hyperlink: source.isHyperlink),
                    order: WordPropertyPreservation.runOrder
                )
            }
        } else {
            properties = WordPropertyPreservation.sorted(
                modeledRunProperties(format, hyperlink: hyperlink), order: WordPropertyPreservation.runOrder
            )
        }
        if let source = format.source.value, source.token !== document.importToken,
           let index = properties.firstIndex(where: { $0.localName == "rStyle" }) {
            if let id = characterStyleID(of: format, source: source) {
                properties[index] = SwiftOfficeCore.XMLElement("w:rStyle", [("w:val", id)])
            } else {
                properties.remove(at: index)
            }
        }
        // Several runs may have come from one, and part of it may stay as read.
        if let index = properties.firstIndex(where: { $0.localName == "rPrChange" }), properties[index][attribute: "w:id"] != nil {
            properties[index][attribute: "w:id"] = String(revisionID)
            revisionID += 1
        }
        return properties.isEmpty ? nil : SwiftOfficeCore.XMLElement("w:rPr", elements: properties)
    }

    /// The character style of content that was read from another document.
    private mutating func characterStyleID(of format: WordRunFormat, source: WordRunFormatSource) -> String? {
        guard let id = format.styleID else { return styles.hyperlinkID() }
        if id != source.original.styleID, styles.hasStyle(id: id) { return id }
        return styles.adopt(id, from: source.token)
    }

    private mutating func modeledRunProperties(
        _ format: WordRunFormat,
        hyperlink: Bool
    ) -> [SwiftOfficeCore.XMLElement] {
        var properties: [SwiftOfficeCore.XMLElement] = []
        if let customRStyle = format.styleID, !customRStyle.isEmpty {
            properties.append(SwiftOfficeCore.XMLElement("w:rStyle", [("w:val", customRStyle)]))
        } else if hyperlink {
            properties.append(SwiftOfficeCore.XMLElement("w:rStyle", [("w:val", styles.hyperlinkID())]))
        }
        if let rFontsEl = Self.buildRunFontsElement(for: format) {
            properties.append(rFontsEl)
        }
        Self.appendToggle("w:b", format.isBold, to: &properties)
        Self.appendToggle("w:bCs", format.isBold, to: &properties)
        Self.appendToggle("w:i", format.isItalic, to: &properties)
        Self.appendToggle("w:iCs", format.isItalic, to: &properties)
        Self.appendToggle("w:caps", format.isAllCaps, to: &properties)
        Self.appendToggle("w:smallCaps", format.isSmallCaps, to: &properties)
        if format.isDoubleStrikethrough != true {
            Self.appendToggle("w:strike", format.isStrikethrough, to: &properties)
        }
        Self.appendToggle("w:dstrike", format.isDoubleStrikethrough, to: &properties)
        if let color = format.color.flatMap(\.hexString) {
            properties.append(SwiftOfficeCore.XMLElement("w:color", [("w:val", color)]))
        }
        if let charSpacing = format.characterSpacing, charSpacing != 0 {
            properties.append(SwiftOfficeCore.XMLElement("w:spacing", [("w:val", WordXML.twips(charSpacing))]))
        }
        if let size = format.fontSize, size > 0 {
            let halfPoints = String(WordXML.integer(size * 2))
            properties += [
                SwiftOfficeCore.XMLElement("w:sz", [("w:val", halfPoints)]),
                SwiftOfficeCore.XMLElement("w:szCs", [("w:val", halfPoints)])
            ]
        }
        let highlightColor = format.highlightColor.flatMap(\.hexString)
        let namedHighlight = highlightColor.flatMap { hex in WordXML.highlightHex.first { $0.value == hex }?.key }
        if let namedHighlight {
            properties.append(SwiftOfficeCore.XMLElement("w:highlight", [("w:val", namedHighlight)]))
        }
        if format.isUnderlined == false {
            properties.append(SwiftOfficeCore.XMLElement("w:u", [("w:val", "none")]))
        } else if format.isUnderlined == true || format.underlineStyle != nil {
            let uVal = format.underlineStyle?.rawValue ?? "single"
            var uAttrs = [("w:val", uVal)]
            if let uCol = format.underlineColor.flatMap(\.hexString) {
                uAttrs.append(("w:color", uCol))
            }
            properties.append(SwiftOfficeCore.XMLElement("w:u", uAttrs))
        }
        if let highlightColor, namedHighlight == nil {
            properties.append(SwiftOfficeCore.XMLElement(
                "w:shd",
                [("w:val", "clear"), ("w:color", "auto"), ("w:fill", highlightColor)]
            ))
        }
        if format.verticalPosition != .baseline {
            properties.append(SwiftOfficeCore.XMLElement("w:vertAlign", [("w:val", format.verticalPosition.rawValue)]))
        }
        Self.appendToggle("w:rtl", format.isRightToLeft, to: &properties)
        Self.appendToggle("w:vanish", format.isHidden, to: &properties)
        return properties
    }

    private static func buildRunFontsElement(
        for format: WordRunFormat
    ) -> SwiftOfficeCore.XMLElement? {
        if let raw = format.rawFontSlots, !raw.isEmpty {
            let rawLatin = raw.ascii ?? raw.hAnsi
            let latinMatches = (rawLatin == format.fontName)
                || (rawLatin == nil && (raw.asciiTheme != nil || raw.hAnsiTheme != nil))
            let eaMatches = (raw.eastAsia == format.eastAsianFontName)
                || (raw.eastAsia == format.fontName && format.eastAsianFontName == nil)
                || (raw.eastAsia == nil && raw.eastAsiaTheme != nil)
            if latinMatches && eaMatches {
                var attrs: [(String, String)] = []
                if let v = raw.ascii { attrs.append(("w:ascii", v)) }
                if let v = raw.hAnsi { attrs.append(("w:hAnsi", v)) }
                if let v = raw.eastAsia { attrs.append(("w:eastAsia", v)) }
                if let v = raw.complexScript { attrs.append(("w:cs", v)) }
                if let v = raw.asciiTheme { attrs.append(("w:asciiTheme", v)) }
                if let v = raw.hAnsiTheme { attrs.append(("w:hAnsiTheme", v)) }
                if let v = raw.eastAsiaTheme { attrs.append(("w:eastAsiaTheme", v)) }
                if let v = raw.complexScriptTheme { attrs.append(("w:cstheme", v)) }
                if !attrs.isEmpty {
                    return SwiftOfficeCore.XMLElement("w:rFonts", attrs)
                }
            }
        }

        var attrs: [(String, String)] = []
        if let latin = format.fontName {
            attrs.append(("w:ascii", latin))
            attrs.append(("w:hAnsi", latin))
        }
        if let ea = format.eastAsianFontName ?? format.fontName {
            if format.eastAsianFontName != nil || format.fontName != nil {
                attrs.append(("w:eastAsia", ea))
            }
        }
        if let cs = format.complexScriptFontName ?? format.fontName {
            attrs.append(("w:cs", cs))
        }
        return attrs.isEmpty ? nil : SwiftOfficeCore.XMLElement("w:rFonts", attrs)
    }
}
