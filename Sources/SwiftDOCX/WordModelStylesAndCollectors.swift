import Foundation
import SwiftOfficeCore
import SwiftOfficeRender

// MARK: - Resolved Paragraph, Character and Table Style Sheets

enum WordTableStyleConditionType: String, Sendable, Hashable, CaseIterable {
    case firstRow
    case lastRow
    case firstCol
    case lastCol
    case band1Horz
    case band2Horz
    case band1Vert
    case band2Vert
    case nwCell
    case neCell
    case swCell
    case seCell
}

struct WordResolvedTableCondition: Sendable, Hashable {
    var shadingColor: OfficeColor?
    var borders: WordBorders?
    var padding: WordCellPadding?
    var verticalAlignment: WordVerticalAlignment?
    /// Run and paragraph properties for the cell's text, weakest first.
    var text: [WordResolvedStyle] = []

    mutating func merge(from overlay: WordResolvedTableCondition) {
        if let v = overlay.shadingColor { shadingColor = v }
        if let v = overlay.padding { padding = v }
        if let v = overlay.verticalAlignment { verticalAlignment = v }
        text += overlay.text
        if let overB = overlay.borders {
            var cur = borders ?? WordBorders()
            if let b = overB.top { cur.top = b }
            if let b = overB.bottom { cur.bottom = b }
            if let b = overB.left { cur.left = b }
            if let b = overB.right { cur.right = b }
            if let b = overB.insideHorizontal { cur.insideHorizontal = b }
            if let b = overB.insideVertical { cur.insideVertical = b }
            borders = cur
        }
    }
}

struct WordResolvedTableStyle: Sendable, Hashable {
    var styleID: String
    var name: String?
    var basedOn: String?
    var borders: WordBorders?
    var cellPadding: WordCellPadding?
    var shadingColor: OfficeColor?
    var rowBandSize: Int?
    var colBandSize: Int?
    var baseCondition = WordResolvedTableCondition()
    var conditions: [WordTableStyleConditionType: WordResolvedTableCondition] = [:]

    var hasAnyVisibleBorder: Bool {
        func check(_ b: WordBorders?) -> Bool {
            guard let b else { return false }
            return [b.top, b.bottom, b.left, b.right, b.insideHorizontal, b.insideVertical]
                .compactMap { $0 }
                .contains { $0.style != .none && $0.width > 0 }
        }
        if check(borders) || check(baseCondition.borders) { return true }
        return conditions.values.contains { check($0.borders) }
    }
}

struct WordResolvedStyle: Sendable, Hashable {
    var styleID: String
    var styleType: String = "paragraph"
    var name: String?
    var basedOn: String?
    var outlineLevel: Int?
    /// `w:framePr`.
    var frame: SwiftOfficeCore.XMLElement?
    var fontName: String?
    var eastAsianFontName: String?
    var complexScriptFontName: String?
    var fontSize: Double?
    var isBold: Bool?
    var isItalic: Bool?
    /// `w:szCs`, `w:bCs` and `w:iCs`: size and weight of Arabic, Hebrew, Thai and other complex scripts.
    var complexFontSize: Double?
    var complexBold: Bool?
    var complexItalic: Bool?
    var isUnderlined: Bool?
    var underlineStyle: WordUnderlineStyle?
    var underlineColor: OfficeColor?
    var isStrikethrough: Bool?
    var isDoubleStrikethrough: Bool?
    var isSmallCaps: Bool?
    var isAllCaps: Bool?
    var color: OfficeColor?
    var highlightColor: OfficeColor?
    var characterSpacing: Double?
    /// `w:w`, where 1 is the width of the font.
    var characterScale: Double?
    /// `w:lang`: the language of the text, and that of complex scripts.
    var language: String?
    var complexLanguage: String?
    var verticalPosition: WordVerticalPosition?
    var isHidden: Bool?
    /// `w:rtl` of the runs.
    var isRightToLeft: Bool?
    /// `w:bidi` of the paragraphs.
    var isRightToLeftParagraph: Bool?
    var alignment: WordAlignment?
    var spacingBefore: Double?
    var spacingAfter: Double?
    /// `w:beforeAutospacing` and `w:afterAutospacing`, the distances of paragraphs in web pages.
    var hasAutomaticSpaceBefore: Bool?
    var hasAutomaticSpaceAfter: Bool?
    /// `w:beforeLines` and `w:afterLines`: distances in lines of the document grid.
    var linesBefore: Double?
    var linesAfter: Double?
    var lineSpacing: Double?
    var lineSpacingRule: WordLineSpacingRule?
    var indentLeft: Double?
    var indentRight: Double?
    var firstLineIndent: Double?
    var keepsWithNext: Bool?
    var keepsLinesTogether: Bool?
    var startsNewPage: Bool?
    var shadingColor: OfficeColor?
    var clearsShading = false
    var borders: WordBorders?
    var contextualSpacing: Bool?
    var widowControl: Bool?
    var snapToGrid: Bool?
    var hangsPunctuation: Bool?
    var numbering: WordStyleNumbering?
    var tabStops: [WordTabStop] = []
    var clearedTabStops: [Double] = []
}

/// The list level a paragraph style assigns through `w:numPr`.
struct WordStyleNumbering: Sendable, Hashable {
    var numID: Int
    var level: Int
}

/// Document-wide layout switches from `w:settings`.
struct WordLayoutSettings: Sendable, Hashable {
    /// `w:adjustLineHeightInTable`: the document grid also applies inside table cells.
    var gridAppliesInTables = false
    /// `w:doNotUseHTMLParagraphAutoSpacing`: space after and before add up instead of overlapping.
    var addsParagraphSpacing = false
    /// `w:doNotExpandShiftReturn`: justified lines ending in a line break stay ragged.
    var keepsBrokenLinesRagged = false
    /// `compatibilityMode`: 15 since Word 2013. Files without it are laid out as in Word 2007.
    var compatibilityMode = 12
    var defaultTabStop = 36.0
    /// `w:gutterAtTop`: the room for the binding is above the text, not to its left.
    var hasGutterAtTop = false
    /// `w:mirrorMargins`: even pages have the left and right margins the other way round.
    var mirrorsMargins = false
    /// `w:noColumnBalance`: columns are filled one after the other, also above a section that goes on below them.
    var keepsColumnsUnbalanced = false
    /// `w:characterSpacingControl`: punctuation of East Asian text stands closer to other punctuation.
    var compressesPunctuation = false
    var footnotes = WordNoteFormat.footnotes
    var endnotes = WordNoteFormat.endnotes

    init() {}

    init(_ settings: SwiftOfficeCore.XMLElement?) {
        let compat = settings?.firstChild(localName: "compat")
        func isOn(_ name: String) -> Bool { compat?.firstChild(localName: name).map { WordXML.isOn($0) } ?? false }
        gridAppliesInTables = isOn("adjustLineHeightInTable")
        addsParagraphSpacing = isOn("doNotUseHTMLParagraphAutoSpacing")
        keepsBrokenLinesRagged = isOn("doNotExpandShiftReturn")
        keepsColumnsUnbalanced = isOn("noColumnBalance")
        let mode = compat?.children(localName: "compatSetting").first { $0.attribute(localName: "name") == "compatibilityMode" }
        compatibilityMode = mode?.attribute(localName: "val").flatMap(Int.init) ?? compatibilityMode
        if let stop = settings?.firstChild(localName: "defaultTabStop")?.points("val"), stop > 1 { defaultTabStop = stop }
        hasGutterAtTop = settings?.firstChild(localName: "gutterAtTop").map { WordXML.isOn($0) } ?? false
        compressesPunctuation = settings?.firstChild(localName: "characterSpacingControl")?
            .attribute(localName: "val")?.hasPrefix("compressPunctuation") ?? false
        mirrorsMargins = settings?.firstChild(localName: "mirrorMargins").map { WordXML.isOn($0) } ?? false
        footnotes = footnotes.overridden(by: WordSchema.wordChild("footnotePr", of: settings))
        endnotes = endnotes.overridden(by: WordSchema.wordChild("endnotePr", of: settings))
    }
}

struct WordResolvedStyleSheet: Sendable, Hashable {
    /// `w:docDefaults`; `nil` for documents without a style sheet, see `completed()`.
    var defaults: WordResolvedStyle? {
        get { storedDefaults.first }
        set { storedDefaults = newValue.map { [$0] } ?? [] }
    }
    /// In an array to keep the value small, which layout holds on the stack for every table in another.
    private var storedDefaults: [WordResolvedStyle] = []
    var defaultParagraphStyleID: String?
    var layout = WordLayoutSettings()
    /// Colours and fonts for charts and links.
    var theme = Theme.office
    var stylesByID: [String: WordResolvedStyle] = [:]
    /// Lowercased paragraph style names, for documents with localized style IDs.
    var paragraphStyleIDByName: [String: String] = [:]
    var tableStylesByID: [String: WordResolvedTableStyle] = [:]
    /// The import that the styles come from; see `completed(home:)`.
    var home = WordOpaque<WordImportToken>()
    /// `w:lang` of the defaults. On the heap, because the layout has many copies of this value on the stack.
    var languages = WordOpaque<WordBoxed<(latin: String?, eastAsian: String?)>>()

    /// Every paragraph walks up its chain of styles. Real files stay below a dozen; a longer chain ends here.
    private static let maxChain = 64

    /// Returns the styles that lost what they are based on.
    @discardableResult
    mutating func shortenChains() -> Set<String> {
        var parents = stylesByID.compactMapValues(\.basedOn)
        parents.merge(tableStylesByID.compactMapValues(\.basedOn)) { own, _ in own }
        guard parents.count > Self.maxChain else { return [] }
        var depths: [String: Int] = [:]
        var ends: Set<String> = []
        for start in parents.keys.sorted() {
            var path: [String] = []
            var onPath: Set<String> = []
            var current: String? = start
            while let id = current, depths[id] == nil, onPath.insert(id).inserted {
                path.append(id)
                current = parents[id]
            }
            var depth = current.flatMap { depths[$0] } ?? 0
            for id in path.reversed() {
                if depth == Self.maxChain {
                    ends.insert(id)
                    depth = 0
                }
                depth += 1
                depths[id] = depth
            }
        }
        for id in ends {
            stylesByID[id]?.basedOn = nil
            tableStylesByID[id]?.basedOn = nil
        }
        return ends
    }

    /// The styles as saving writes them: with those that paragraphs and tables can use without the file having them.
    func completed(home: WordImportToken?) -> WordResolvedStyleSheet {
        var builtIn = WordStyleIDs.builtIn
        builtIn.home.value = home
        guard defaults != nil else {
            builtIn.layout = layout
            return builtIn
        }
        var result = self
        result.home.value = home
        for (name, id) in builtIn.paragraphStyleIDByName where paragraphStyleIDByName[name] == nil && stylesByID[id] == nil {
            result.paragraphStyleIDByName[name] = id
            result.stylesByID[id] = builtIn.stylesByID[id]
            if id != "Normal" { result.stylesByID[id]?.basedOn = paragraphStyleIDByName["normal"] ?? "Normal" }
        }
        return result
    }

    /// The styles for the text of a shape, whose own style has the colour for text that nothing else colours.
    func coloured(_ color: OfficeColor?) -> WordResolvedStyleSheet {
        var result = self
        if let color, defaults?.color == nil { result.defaults?.color = color }
        return result
    }

    /// The paragraph's style and its ancestors, root first. The source style ID wins over `style`,
    /// which only approximates styles based on a built-in one.
    func paragraphChain(for paragraph: WordParagraph) -> [WordResolvedStyle] {
        let token = paragraph.source.value?.token
        if let id = paragraph.sourceStyleID {
            let chain = styleChain(startingAt: id, readBy: token)
            if !chain.isEmpty { return chain }
        }
        let (id, name): (String, String) = switch paragraph.style {
        case .normal: (defaultParagraphStyleID ?? "Normal", "normal")
        case .title: ("Title", "title")
        case .heading(let level): ("Heading\(level)", "heading \(level)")
        case .custom(let id): (id, "")
        }
        if stylesByID[id] != nil { return styleChain(startingAt: id) }
        if case .custom = paragraph.style { return styleChain(startingAt: id, readBy: token) }
        return styleChain(startingAt: paragraphStyleIDByName[name])
    }

    /// The styles of another document, if `token` stands for one.
    private func foreignSheet(_ token: WordImportToken?) -> WordResolvedStyleSheet? {
        token === home.value ? nil : token?.sheet
    }

    /// The chain of a style that content was read with. As when `WordStyleIDs.adopt` saves it, a style of this document
    /// takes the place of one with the same name.
    func styleChain(startingAt styleID: String, readBy token: WordImportToken?) -> [WordResolvedStyle] {
        guard let foreign = foreignSheet(token) else { return styleChain(startingAt: styleID) }
        let chain = foreign.styleChain(startingAt: styleID)
        for (index, style) in chain.enumerated().reversed() {
            guard let name = style.name?.lowercased() else { continue }
            let own = style.styleType == "paragraph" ? paragraphStyleIDByName[name] : stylesByID.first {
                $0.value.styleType == style.styleType && $0.value.name?.lowercased() == name
            }?.key
            if let own { return styleChain(startingAt: own) + chain[(index + 1)...] }
        }
        return chain
    }

    func resolvedTableStyle(for styleID: String?, readBy token: WordImportToken?) -> WordResolvedTableStyle? {
        guard let foreign = foreignSheet(token) else { return resolvedTableStyle(for: styleID) }
        guard let style = foreign.resolvedTableStyle(for: styleID) else { return nil }
        let own = tableStylesByID.first { $0.value.name?.lowercased() == style.name?.lowercased() }?.key
        return own.map { resolvedTableStyle(for: $0) } ?? style
    }

    func styleChain(startingAt styleID: String?) -> [WordResolvedStyle] {
        guard let start = styleID else { return [] }
        var chain: [WordResolvedStyle] = []
        var visited: Set<String> = []
        var cursor: String? = start
        while let id = cursor, visited.insert(id).inserted, let def = stylesByID[id] {
            chain.append(def)
            cursor = def.basedOn
        }
        return chain.reversed()
    }

    func resolvedTableStyle(for styleID: String?) -> WordResolvedTableStyle? {
        guard let start = styleID else { return nil }
        var chain: [WordResolvedTableStyle] = []
        var visited: Set<String> = []
        var cursor: String? = start
        while let id = cursor, visited.insert(id).inserted, let def = tableStylesByID[id] {
            chain.append(def)
            cursor = def.basedOn
        }
        guard !chain.isEmpty else { return nil }
        var merged = WordResolvedTableStyle(styleID: start)
        for def in chain.reversed() {
            if let n = def.name { merged.name = n }
            if let p = def.cellPadding { merged.cellPadding = p }
            if let s = def.shadingColor { merged.shadingColor = s }
            if let rBand = def.rowBandSize { merged.rowBandSize = max(1, rBand) }
            if let cBand = def.colBandSize { merged.colBandSize = max(1, cBand) }
            if let overB = def.borders {
                var cur = merged.borders ?? WordBorders()
                if let b = overB.top { cur.top = b }
                if let b = overB.bottom { cur.bottom = b }
                if let b = overB.left { cur.left = b }
                if let b = overB.right { cur.right = b }
                if let b = overB.insideHorizontal { cur.insideHorizontal = b }
                if let b = overB.insideVertical { cur.insideVertical = b }
                merged.borders = cur
            }
            merged.baseCondition.merge(from: def.baseCondition)
            for (condType, condVal) in def.conditions {
                var existing = merged.conditions[condType] ?? WordResolvedTableCondition()
                existing.merge(from: condVal)
                merged.conditions[condType] = existing
            }
        }
        return merged
    }
}

// MARK: - Revision and Content Control Collectors

enum WordRevisionCollector {
    static func collect(in blocks: [WordBlock], sectionIndex: Int, into list: inout [WordRevisionSummary]) {
        for (pIdx, block) in blocks.enumerated() {
            switch block {
            case .pageBreak, .preserved:
                break
            case .paragraph(let para):
                collectInlines(para.content, sectionIndex: sectionIndex, paragraphIndex: pIdx, into: &list)
            case .table(let tbl):
                for row in tbl.rows {
                    for cell in row.cells {
                        collect(in: cell.blocks, sectionIndex: sectionIndex, into: &list)
                    }
                }
            }
        }
    }

    private static func collectInlines(
        _ inlines: [WordInline],
        sectionIndex: Int,
        paragraphIndex: Int,
        into list: inout [WordRevisionSummary]
    ) {
        for item in inlines {
            if case .revision(let rev) = item {
                let text = WordInline.plainText(of: rev.content)
                list.append(WordRevisionSummary(
                    id: rev.id,
                    type: rev.type,
                    author: rev.author,
                    text: text,
                    sectionIndex: sectionIndex,
                    paragraphIndex: paragraphIndex,
                    timestamp: rev.timestamp
                ))
                collectInlines(rev.content, sectionIndex: sectionIndex, paragraphIndex: paragraphIndex, into: &list)
            } else if case .shape(let shape) = item {
                collect(in: shape.textBlocks, sectionIndex: sectionIndex, into: &list)
            }
        }
    }
}

enum WordContentControlCollector {
    static func collect(in blocks: [WordBlock], into list: inout [WordContentControlSummary]) {
        for block in blocks {
            switch block {
            case .pageBreak, .preserved:
                break
            case .paragraph(let para):
                if let info = para.contentControl {
                    list.append(WordContentControlSummary(
                        id: info.id, alias: info.alias, tag: info.tag, kind: info.kind, textValue: para.plainText
                    ))
                }
                var idx = 0
                while idx < para.content.count {
                    if case .text(let run) = para.content[idx], let info = run.contentControl {
                        var combined = run.text
                        var next = idx + 1
                        while next < para.content.count,
                              case .text(let nextRun) = para.content[next],
                              nextRun.contentControl == info {
                            combined += nextRun.text
                            next += 1
                        }
                        list.append(WordContentControlSummary(
                            id: info.id, alias: info.alias, tag: info.tag, kind: info.kind, textValue: combined
                        ))
                        idx = next
                    } else {
                        idx += 1
                    }
                }
                for inline in para.content {
                    if case .shape(let shape) = inline {
                        collect(in: shape.textBlocks, into: &list)
                    } else if case .revision(let rev) = inline {
                        collect(in: [.paragraph(WordParagraph(content: rev.content))], into: &list)
                    }
                }
            case .table(let tbl):
                if let info = tbl.contentControl {
                    let text = tbl.rows.flatMap(\.cells).flatMap(\.blocks).compactMap { blk -> String? in
                        if case .paragraph(let p) = blk { return p.plainText }
                        return nil
                    }.joined(separator: " ")
                    list.append(WordContentControlSummary(
                        id: info.id, alias: info.alias, tag: info.tag, kind: info.kind, textValue: text
                    ))
                }
                for row in tbl.rows {
                    for cell in row.cells {
                        collect(in: cell.blocks, into: &list)
                    }
                }
            }
        }
    }
}
