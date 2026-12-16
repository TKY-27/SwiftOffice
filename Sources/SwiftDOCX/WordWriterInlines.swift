import Foundation
import SwiftOfficeCore
import SwiftOfficeRender

// MARK: - Blocks, Paragraphs & Multi-Paragraph Comment Span Serialization

extension WordWriter {
    static func buildCommentTracker(for blocks: [WordBlock]) -> WordCommentSpanTracker {
        var tracker = WordCommentSpanTracker()
        scanBlocksForComments(blocks, tracker: &tracker)
        tracker.cursor = 0
        return tracker
    }

    private static func scanBlocksForComments(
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
        return try serializeBlocks(
            blocks,
            part: part,
            pageTextWidth: pageTextWidth,
            comments: &comments
        )
    }

    mutating func serializeBlocks(
        _ blocks: [WordBlock],
        part: String,
        pageTextWidth: Double,
        comments: inout WordCommentSpanTracker
    ) throws(OfficeError) -> [SwiftOfficeCore.XMLElement] {
        var elements: [SwiftOfficeCore.XMLElement] = []
        numbering.beginSequence()
        for block in blocks {
            switch block {
            case .paragraph(let paragraph):
                let pEl = try self.paragraph(paragraph, part: part, comments: &comments)
                elements.append(wrapSDTIfNeeded(pEl, info: paragraph.contentControl))
            case .table(let table):
                numbering.beginSequence()
                let tEl = try self.table(
                    table,
                    part: part,
                    pageTextWidth: pageTextWidth,
                    comments: &comments
                )
                elements.append(wrapSDTIfNeeded(tEl, info: table.contentControl))
            case .pageBreak:
                numbering.beginSequence()
                elements.append(SwiftOfficeCore.XMLElement("w:p", elements: [
                    SwiftOfficeCore.XMLElement("w:r", elements: [
                        SwiftOfficeCore.XMLElement("w:br", [("w:type", "page")])
                    ])
                ]))
            case .preserved(let node):
                elements.append(emitPreservedElement(node, intoPart: part))
            }
        }
        return elements
    }

    private mutating func allocateSDTID(_ preferred: Int) -> Int {
        if preferred != 0 && usedSDTIDs.insert(preferred).inserted {
            return preferred
        }
        while !usedSDTIDs.insert(nextSDTID).inserted {
            nextSDTID += 1
        }
        let allocated = nextSDTID
        nextSDTID += 1
        return allocated
    }

    mutating func wrapSDTIfNeeded(
        _ element: SwiftOfficeCore.XMLElement,
        info: WordContentControlInfo?
    ) -> SwiftOfficeCore.XMLElement {
        guard let info else { return element }
        return wrapSDTElements([element], info: info)
    }

    mutating func wrapSDTElements(
        _ elements: [SwiftOfficeCore.XMLElement],
        info: WordContentControlInfo
    ) -> SwiftOfficeCore.XMLElement {
        let uniqueID = allocateSDTID(info.id)
        var prChildren: [SwiftOfficeCore.XMLElement] = []
        if let alias = info.alias, !alias.isEmpty {
            prChildren.append(SwiftOfficeCore.XMLElement("w:alias", [("w:val", alias)]))
        }
        if let tag = info.tag, !tag.isEmpty {
            prChildren.append(SwiftOfficeCore.XMLElement("w:tag", [("w:val", tag)]))
        }
        prChildren.append(SwiftOfficeCore.XMLElement("w:id", [("w:val", String(uniqueID))]))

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
                SwiftOfficeCore.XMLElement("w:listItem", [("w:displayText", $0), ("w:value", $0)])
            }))
        case .date(let fmt):
            let dateChildren = fmt.map { [SwiftOfficeCore.XMLElement("w:dateFormat", [("w:val", $0)])] } ?? []
            prChildren.append(SwiftOfficeCore.XMLElement("w:date", elements: dateChildren))
        }
        return SwiftOfficeCore.XMLElement("w:sdt", elements: [
            SwiftOfficeCore.XMLElement("w:sdtPr", elements: prChildren),
            SwiftOfficeCore.XMLElement("w:sdtContent", elements: elements)
        ])
    }

    private mutating func paragraph(
        _ paragraph: WordParagraph,
        part: String,
        comments: inout WordCommentSpanTracker
    ) throws(OfficeError) -> SwiftOfficeCore.XMLElement {
        let properties = buildParagraphProperties(paragraph)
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
        return SwiftOfficeCore.XMLElement("w:p", elements: children)
    }

    private mutating func buildParagraphProperties(
        _ paragraph: WordParagraph
    ) -> [SwiftOfficeCore.XMLElement] {
        var properties: [SwiftOfficeCore.XMLElement] = []
        if let styleID = styles.id(for: paragraph.style) {
            properties.append(SwiftOfficeCore.XMLElement("w:pStyle", [("w:val", styleID)]))
        }
        if paragraph.keepNext { properties.append(SwiftOfficeCore.XMLElement("w:keepNext")) }
        if paragraph.keepLines { properties.append(SwiftOfficeCore.XMLElement("w:keepLines")) }
        if paragraph.pageBreakBefore { properties.append(SwiftOfficeCore.XMLElement("w:pageBreakBefore")) }

        if let list = paragraph.list {
            let level = min(max(list.level, 0), 8)
            let numID = numbering.numID(for: list)
            properties.append(SwiftOfficeCore.XMLElement("w:numPr", elements: [
                SwiftOfficeCore.XMLElement("w:ilvl", [("w:val", String(level))]),
                SwiftOfficeCore.XMLElement("w:numId", [("w:val", String(numID))])
            ]))
        } else {
            numbering.beginSequence()
        }

        if let borders = paragraph.borders,
           let bdrEl = serializeBorders(name: "w:pBdr", borders: borders, includeInside: false) {
            properties.append(bdrEl)
        }
        if let shd = paragraph.shadingColor.flatMap(WordXML.hexColor) {
            properties.append(SwiftOfficeCore.XMLElement(
                "w:shd",
                [("w:val", "clear"), ("w:color", "auto"), ("w:fill", shd)]
            ))
        }
        if !paragraph.tabStops.isEmpty {
            let tabs = paragraph.tabStops.map { stop -> SwiftOfficeCore.XMLElement in
                var attrs = [("w:val", stop.alignment.rawValue), ("w:pos", WordXML.twips(stop.positionPt))]
                if stop.leader != .none {
                    attrs.append(("w:leader", stop.leader.rawValue))
                }
                return SwiftOfficeCore.XMLElement("w:tab", attrs)
            }
            properties.append(SwiftOfficeCore.XMLElement("w:tabs", elements: tabs))
        }
        if paragraph.isRightToLeft {
            properties.append(SwiftOfficeCore.XMLElement("w:bidi"))
        }
        appendSpacingAndIndentProperties(paragraph, into: &properties)
        return properties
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
                spacing += [("w:line", String(Int((line * 240).rounded()))), ("w:lineRule", "auto")]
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
            let value = alignment == .justify ? "both" : alignment.rawValue
            properties.append(SwiftOfficeCore.XMLElement("w:jc", [("w:val", value)]))
        }
    }
}

// MARK: - Inlines, Runs, Hyperlinks, Fields, Ruby & Scoped Relationship Remapping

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
            if case .text(let run) = content[index], let link = run.link {
                var runs: [SwiftOfficeCore.XMLElement] = []
                while index < content.endIndex, case .text(let linked) = content[index], linked.link == link {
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

            if case .text(let run) = content[index], run.link == nil, let sdt = run.contentControl {
                var sdtRuns: [SwiftOfficeCore.XMLElement] = []
                while index < content.endIndex,
                      case .text(let grouped) = content[index],
                      grouped.link == nil,
                      grouped.contentControl == sdt {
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
            children.append(SwiftOfficeCore.XMLElement("w:r", elements: [try drawing(image, part: part)]))
        case .field(let field):
            children += fieldRuns(field)
        case .ruby(let ruby):
            children.append(rubyElement(ruby))
        case .footnoteReference(let id):
            let refStyle = styles.noteReferenceID(kind: "footnote")
            children.append(SwiftOfficeCore.XMLElement("w:r", elements: [
                SwiftOfficeCore.XMLElement("w:rPr", elements: [
                    SwiftOfficeCore.XMLElement("w:rStyle", [("w:val", refStyle)])
                ]),
                SwiftOfficeCore.XMLElement("w:footnoteReference", [("w:id", String(id))])
            ]))
        case .endnoteReference(let id):
            let refStyle = styles.noteReferenceID(kind: "endnote")
            children.append(SwiftOfficeCore.XMLElement("w:r", elements: [
                SwiftOfficeCore.XMLElement("w:rPr", elements: [
                    SwiftOfficeCore.XMLElement("w:rStyle", [("w:val", refStyle)])
                ]),
                SwiftOfficeCore.XMLElement("w:endnoteReference", [("w:id", String(id))])
            ]))
        case .commentReference(let id):
            let idStr = String(id)
            if !comments.hasSpan(for: id) {
                children.append(SwiftOfficeCore.XMLElement("w:commentRangeStart", [("w:id", idStr)]))
                children.append(SwiftOfficeCore.XMLElement("w:commentRangeEnd", [("w:id", idStr)]))
            }
            children.append(SwiftOfficeCore.XMLElement("w:r", elements: [
                SwiftOfficeCore.XMLElement("w:commentReference", [("w:id", idStr)])
            ]))
        case .revision(let rev):
            let idVal = rev.id > 0 ? rev.id : { defer { revisionID += 1 }; return revisionID }()
            var attrs = [("w:id", String(idVal)), ("w:author", rev.author.isEmpty ? "Author" : rev.author)]
            if let date = WordXML.normalizedXSDateTime(rev.date) { attrs.append(("w:date", date)) }
            let tag = rev.type == .insertion ? "w:ins" : "w:del"
            let inner = try serializeInlines(
                rev.content,
                part: part,
                inDeletion: rev.type == .deletion,
                comments: &comments
            )
            children.append(SwiftOfficeCore.XMLElement(tag, attrs, elements: inner))
        case .shape(let shape):
            children.append(SwiftOfficeCore.XMLElement("w:r", elements: [try shapeDrawing(shape, part: part)]))
        case .chart(let chart):
            children.append(SwiftOfficeCore.XMLElement("w:r", elements: [try chartDrawing(chart, part: part)]))
        case .math(let math):
            children.append(emitMathElement(math, intoPart: part))
        case .preserved(let node):
            let remapped = emitPreservedElement(node, intoPart: part)
            if ["drawing", "pict", "object", "sym"].contains(remapped.localName) {
                children.append(SwiftOfficeCore.XMLElement("w:r", elements: [remapped]))
            } else {
                children.append(remapped)
            }
        }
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
        guard !node.relationships.isEmpty else { return node.xml }
        var idMap: [String: String] = [:]
        for rel in node.relationships {
            if rel.isExternal {
                let newID = package.addRelationship(from: part, type: rel.type, target: rel.target, isExternal: true)
                idMap[rel.oldId] = newID
            } else {
                protectPartAndDependencies(rel.target)
                let relTarget = OPCPackage.relativeTarget(to: rel.target, from: part)
                let newID = package.addRelationship(from: part, type: rel.type, target: relTarget, isExternal: false)
                idMap[rel.oldId] = newID
            }
        }
        return Self.remapRelationshipAttributes(in: node.xml, using: idMap, parentScope: [:])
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
        var elements: [SwiftOfficeCore.XMLElement] = [
            SwiftOfficeCore.XMLElement("w:r", elements: rPrList + [
                SwiftOfficeCore.XMLElement("w:fldChar", [("w:fldCharType", "begin")])
            ]),
            SwiftOfficeCore.XMLElement("w:r", elements: rPrList + [
                SwiftOfficeCore.XMLElement("w:instrText", [("xml:space", "preserve")], text: " \(field.instructionText) ")
            ]),
            SwiftOfficeCore.XMLElement("w:r", elements: rPrList + [
                SwiftOfficeCore.XMLElement("w:fldChar", [("w:fldCharType", "separate")])
            ])
        ]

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
            if !cached.isEmpty {
                elements.append(SwiftOfficeCore.XMLElement("w:r", elements: rPrList + [
                    SwiftOfficeCore.XMLElement("w:t", [("xml:space", "preserve")], text: cached)
                ]))
            }
        }

        elements.append(SwiftOfficeCore.XMLElement("w:r", elements: rPrList + [
            SwiftOfficeCore.XMLElement("w:fldChar", [("w:fldCharType", "end")])
        ]))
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
                SwiftOfficeCore.XMLElement("w:hps", [("w:val", String(Int((rtSize * 2).rounded())))]),
                SwiftOfficeCore.XMLElement("w:hpsRaise", [("w:val", String(Int((baseSize * 2).rounded())))]),
                SwiftOfficeCore.XMLElement("w:hpsBaseText", [("w:val", String(Int((baseSize * 2).rounded())))]),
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
        if let hashIdx = link.firstIndex(of: "#") {
            let baseURL = String(link[..<hashIdx])
            let fragment = String(link[link.index(after: hashIdx)...])
            if !baseURL.isEmpty {
                let id = package.addRelationship(
                    from: part,
                    type: OPCRelationshipTypes.hyperlink,
                    target: baseURL,
                    isExternal: true
                )
                var attrs = [("r:id", id)]
                if !fragment.isEmpty {
                    attrs.append(("w:anchor", fragment))
                }
                attrs.append(("w:history", "1"))
                return SwiftOfficeCore.XMLElement("w:hyperlink", attrs, elements: runs)
            }
        }
        let id = package.addRelationship(
            from: part,
            type: OPCRelationshipTypes.hyperlink,
            target: link,
            isExternal: true
        )
        return SwiftOfficeCore.XMLElement("w:hyperlink", [("r:id", id), ("w:history", "1")], elements: runs)
    }

    /// One `w:r` per text segment; `\t` and `\n` in run text become `w:tab` and `w:br`.
    private mutating func textRuns(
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
            case "\n", "\r\n", "\r":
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
        var properties: [SwiftOfficeCore.XMLElement] = []
        if let customRStyle = format.styleID, !customRStyle.isEmpty {
            properties.append(SwiftOfficeCore.XMLElement("w:rStyle", [("w:val", customRStyle)]))
        } else if hyperlink {
            properties.append(SwiftOfficeCore.XMLElement("w:rStyle", [("w:val", styles.hyperlinkID())]))
        }
        if let rFontsEl = Self.buildRunFontsElement(for: format) {
            properties.append(rFontsEl)
        }
        if format.bold {
            properties.append(SwiftOfficeCore.XMLElement("w:b"))
            properties.append(SwiftOfficeCore.XMLElement("w:bCs"))
        }
        if format.italic {
            properties.append(SwiftOfficeCore.XMLElement("w:i"))
            properties.append(SwiftOfficeCore.XMLElement("w:iCs"))
        }
        if format.allCaps { properties.append(SwiftOfficeCore.XMLElement("w:caps")) }
        if format.smallCaps { properties.append(SwiftOfficeCore.XMLElement("w:smallCaps")) }
        if format.doubleStrikethrough {
            properties.append(SwiftOfficeCore.XMLElement("w:dstrike"))
        } else if format.strikethrough {
            properties.append(SwiftOfficeCore.XMLElement("w:strike"))
        }
        if let color = format.color.flatMap(WordXML.hexColor) {
            properties.append(SwiftOfficeCore.XMLElement("w:color", [("w:val", color)]))
        }
        if let charSpacing = format.characterSpacing, charSpacing != 0 {
            properties.append(SwiftOfficeCore.XMLElement("w:spacing", [("w:val", WordXML.twips(charSpacing))]))
        }
        if let size = format.fontSize, size > 0 {
            let halfPoints = String(Int((size * 2).rounded()))
            properties += [
                SwiftOfficeCore.XMLElement("w:sz", [("w:val", halfPoints)]),
                SwiftOfficeCore.XMLElement("w:szCs", [("w:val", halfPoints)])
            ]
        }
        let highlight = format.highlightColor.flatMap(WordXML.hexColor)
        let namedHighlight = highlight.flatMap { hex in WordXML.highlightHex.first { $0.value == hex }?.key }
        if let namedHighlight {
            properties.append(SwiftOfficeCore.XMLElement("w:highlight", [("w:val", namedHighlight)]))
        }
        if format.underline || format.underlineStyle != nil {
            let uVal = format.underlineStyle?.rawValue ?? "single"
            var uAttrs = [("w:val", uVal)]
            if let uCol = format.underlineColor.flatMap(WordXML.hexColor) {
                uAttrs.append(("w:color", uCol))
            }
            properties.append(SwiftOfficeCore.XMLElement("w:u", uAttrs))
        }
        if let highlight, namedHighlight == nil {
            properties.append(SwiftOfficeCore.XMLElement(
                "w:shd",
                [("w:val", "clear"), ("w:color", "auto"), ("w:fill", highlight)]
            ))
        }
        if format.verticalPosition != .baseline {
            properties.append(SwiftOfficeCore.XMLElement("w:vertAlign", [("w:val", format.verticalPosition.rawValue)]))
        }
        if format.isRightToLeft {
            properties.append(SwiftOfficeCore.XMLElement("w:rtl"))
        }
        return properties.isEmpty ? nil : SwiftOfficeCore.XMLElement("w:rPr", elements: properties)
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
                if let v = raw.cs { attrs.append(("w:cs", v)) }
                if let v = raw.asciiTheme { attrs.append(("w:asciiTheme", v)) }
                if let v = raw.hAnsiTheme { attrs.append(("w:hAnsiTheme", v)) }
                if let v = raw.eastAsiaTheme { attrs.append(("w:eastAsiaTheme", v)) }
                if let v = raw.cstheme { attrs.append(("w:cstheme", v)) }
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
