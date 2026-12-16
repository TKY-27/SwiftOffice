import Foundation
import SwiftOfficeCore
import SwiftOfficeRender

// MARK: - Resolved Paragraph, Character & Table Style Sheets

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
    var shadingColor: String?
    var borders: WordBorders?
    var padding: WordCellPadding?
    var verticalAlignment: WordVerticalAlignment?
    var bold: Bool?
    var italic: Bool?
    var color: String?
    var fontSize: Double?
    var fontName: String?
    var eastAsianFontName: String?
    var alignment: WordAlignment?

    mutating func merge(from overlay: WordResolvedTableCondition) {
        if let v = overlay.shadingColor { shadingColor = v }
        if let v = overlay.padding { padding = v }
        if let v = overlay.verticalAlignment { verticalAlignment = v }
        if let v = overlay.bold { bold = v }
        if let v = overlay.italic { italic = v }
        if let v = overlay.color { color = v }
        if let v = overlay.fontSize { fontSize = v }
        if let v = overlay.fontName { fontName = v }
        if let v = overlay.eastAsianFontName { eastAsianFontName = v }
        if let v = overlay.alignment { alignment = v }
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
    var shadingColor: String?
    var rowBandSize: Int?
    var colBandSize: Int?
    var baseCondition = WordResolvedTableCondition()
    var conditions: [WordTableStyleConditionType: WordResolvedTableCondition] = [:]

    var hasAnyVisibleBorder: Bool {
        func check(_ b: WordBorders?) -> Bool {
            guard let b else { return false }
            return [b.top, b.bottom, b.left, b.right, b.insideHorizontal, b.insideVertical]
                .compactMap { $0 }
                .contains { $0.style != .none && $0.widthPt > 0 }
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
    var fontName: String?
    var eastAsianFontName: String?
    var complexScriptFontName: String?
    var fontSize: Double?
    var bold: Bool?
    var italic: Bool?
    var underline: Bool?
    var underlineStyle: WordUnderlineStyle?
    var underlineColor: String?
    var strikethrough: Bool?
    var doubleStrikethrough: Bool?
    var smallCaps: Bool?
    var allCaps: Bool?
    var color: String?
    var highlightColor: String?
    var characterSpacing: Double?
    var verticalPosition: WordVerticalPosition?
    var isRightToLeft: Bool?
    var alignment: WordAlignment?
    var spacingBefore: Double?
    var spacingAfter: Double?
    var lineSpacing: Double?
    var lineSpacingRule: WordLineSpacingRule?
    var indentLeft: Double?
    var indentRight: Double?
    var firstLineIndent: Double?
    var keepNext: Bool?
    var keepLines: Bool?
    var pageBreakBefore: Bool?
    var shadingColor: String?
    var borders: WordBorders?
}

struct WordResolvedStyleSheet: Sendable, Hashable {
    var defaultFontName: String?
    var defaultEastAsianFontName: String?
    var defaultComplexScriptFontName: String?
    var defaultFontSize: Double?
    var defaultSpacingAfter: Double?
    var defaultLineSpacing: Double?
    var defaultLineSpacingRule: WordLineSpacingRule?
    var stylesByID: [String: WordResolvedStyle] = [:]
    var tableStylesByID: [String: WordResolvedTableStyle] = [:]

    func inheritedStyle(for paragraphStyle: WordParagraphStyle) -> WordResolvedStyle? {
        switch paragraphStyle {
        case .normal:
            return stylesByID["Normal"]
                ?? stylesByID.values.first { $0.styleType == "paragraph" && $0.name?.lowercased() == "normal" }
        case .title:
            return stylesByID["Title"]
                ?? stylesByID.values.first { $0.styleType == "paragraph" && $0.name?.lowercased() == "title" }
        case .heading(let lvl):
            return stylesByID["Heading\(lvl)"]
                ?? stylesByID.values.first { $0.styleType == "paragraph" && $0.name?.lowercased() == "heading \(lvl)" }
        case .custom(let id):
            return stylesByID[id]
        }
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

// MARK: - Revision & Content Control Collectors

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
                    date: rev.date,
                    text: text,
                    sectionIndex: sectionIndex,
                    paragraphIndex: paragraphIndex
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
