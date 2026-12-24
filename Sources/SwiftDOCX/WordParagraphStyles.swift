import SwiftOfficeCore
import SwiftOfficeRender

/// A style's own values. Keeping the parent separate lets edits to it reach derived styles.
package struct WordParagraphDefinition {
    package var id: String
    package var name: String
    package var parent: String?
    package var outline: Int?
    package var paragraph: WordParagraph
    package var text: WordRunFormat

    package init(
        id: String, name: String, parent: String? = nil, outline: Int? = nil,
        paragraph: WordParagraph = WordParagraph(), text: WordRunFormat = WordRunFormat()
    ) {
        self.id = id
        self.name = name
        self.parent = parent
        self.outline = outline
        self.paragraph = paragraph
        self.text = text
    }

    fileprivate var resolved: WordResolvedStyle {
        let p = paragraph
        return WordResolvedStyle(
            styleID: id, name: name, basedOn: parent, outlineLevel: outline,
            fontName: text.fontName, fontSize: text.fontSize, isBold: text.isBold, isItalic: text.isItalic,
            isUnderlined: text.isUnderlined, color: text.color, alignment: p.alignment,
            spacingBefore: p.spacingBefore, spacingAfter: p.spacingAfter, lineSpacing: p.lineSpacing,
            lineSpacingRule: p.lineSpacingRule, indentLeft: p.indentLeft, indentRight: p.indentRight,
            firstLineIndent: p.firstLineIndent, keepsWithNext: p.keepsWithNext, keepsLinesTogether: p.keepsLinesTogether,
            startsNewPage: p.startsNewPage, shadingColor: p.shadingColor, clearsShading: p.clearsShading, borders: p.borders,
            contextualSpacing: p.hasContextualSpacing, widowControl: p.hasWidowControl,
            tabStops: p.tabStops, clearedTabStops: p.clearedTabStops
        )
    }
}

extension WordResolvedStyle {
    var definition: WordParagraphDefinition {
        var p = WordParagraph(
            alignment: alignment, spacingBefore: spacingBefore, spacingAfter: spacingAfter,
            lineSpacing: lineSpacing, lineSpacingRule: lineSpacingRule, indentLeft: indentLeft, indentRight: indentRight,
            firstLineIndent: firstLineIndent, keepsWithNext: keepsWithNext, keepsLinesTogether: keepsLinesTogether,
            hasWidowControl: widowControl, hasContextualSpacing: contextualSpacing, startsNewPage: startsNewPage,
            shadingColor: shadingColor, borders: borders, tabStops: tabStops
        )
        p.clearedTabStops = clearedTabStops
        p.clearsShading = clearsShading
        let text = WordRunFormat(
            isBold: isBold, isItalic: isItalic, isUnderlined: isUnderlined, fontName: fontName, fontSize: fontSize, color: color
        )
        return WordParagraphDefinition(id: styleID, name: name ?? styleID, parent: basedOn, outline: outlineLevel, paragraph: p, text: text)
    }
}

extension WordDocument {
    package mutating func setParagraphStyles(
        defaults: WordParagraphDefinition, styles: [WordParagraphDefinition], addsSpacing: Bool, tabInterval: Double?
    ) {
        resolvedStyles.defaults = defaults.resolved
        resolvedStyles.defaultParagraphStyleID = "Normal"
        resolvedStyles.layout.addsParagraphSpacing = addsSpacing
        if let tabInterval, tabInterval > 1 { resolvedStyles.layout.defaultTabStop = tabInterval }
        for style in styles {
            resolvedStyles.stylesByID[style.id] = style.resolved
            resolvedStyles.paragraphStyleIDByName[style.name.lowercased()] = style.id
        }
        resolvedStyles.shortenChains()
    }
}

/// The same style and numbering lookup that page layout uses.
package struct WordParagraphStyles {
    private let sheet: WordResolvedStyleSheet
    private let numbering: WordNumberingMap

    package init(_ document: WordDocument) {
        sheet = document.resolvedStyles.completed(home: document.importToken)
        numbering = document.numberingMap
    }

    package var theme: Theme { sheet.theme }
    package var defaults: WordParagraphDefinition? { sheet.defaults?.definition }
    package var defaultID: String { sheet.defaultParagraphStyleID ?? "Normal" }
    package var tabInterval: Double { sheet.layout.defaultTabStop }
    package var addsSpacing: Bool { sheet.layout.addsParagraphSpacing }
    package var definitions: [WordParagraphDefinition] {
        sheet.stylesByID.values.filter { $0.styleType == "paragraph" }.map(\.definition).sorted { $0.id < $1.id }
    }

    package func styleID(_ p: WordParagraph) -> String {
        sheet.paragraphChain(for: p).last?.styleID ?? defaultID
    }

    package func tabs(_ p: WordParagraph) -> [WordTabStop] {
        WordTextCascade(sheet: sheet, table: [], paragraph: p).tabStops(for: p)
    }

    package func listIndents(_ p: WordParagraph) -> (left: Double, first: Double) {
        let list = p.list
        let level = min(8, max(0, list?.level ?? 0))
        let source = list?.numberingID.flatMap { numbering.levelsByNumID[$0]?[level] }
        let fallback = WordNumberingLevel(indentLeft: 36 * Double(level + 1), firstLineIndent: -18)
        let cascade = WordTextCascade(sheet: sheet, table: [], paragraph: p)
        let metrics = WordParagraphMetrics(p, cascade: cascade, listLevel: source ?? fallback)
        return (metrics.indentLeft, metrics.firstLineIndent)
    }
}

extension WordWriter {
    mutating func installParagraphStyles(defaults: WordResolvedStyle, definitions: [String: WordResolvedStyle]) {
        func properties(_ style: WordParagraphDefinition) -> XMLElement {
            var children = modeledParagraphProperties(style.paragraph)
            if let level = style.outline {
                children.append(XMLElement("w:outlineLvl", [("w:val", String(level))]))
            }
            return XMLElement("w:pPr", elements: WordPropertyPreservation.sorted(children))
        }
        let base = defaults.definition
        let run = runProperties(base.text, hyperlink: false)
        var elements = [XMLElement("w:docDefaults", elements: [
            XMLElement("w:rPrDefault", elements: run.map { [$0] } ?? []),
            XMLElement("w:pPrDefault", elements: [properties(base)])
        ])]
        let paragraphStyles = definitions.values.filter { $0.styleType == "paragraph" }.sorted { $0.styleID < $1.styleID }
        var taken = Set(paragraphStyles.map { $0.definition.name.lowercased() })
        var numbers: [String: Int] = [:]
        for style in paragraphStyles {
            let def = style.definition
            var attrs = [("w:type", "paragraph"), ("w:styleId", def.id)]
            if def.id == "Normal" { attrs.append(("w:default", "1")) }
            var name = def.name
            if name.contains(",") {
                // In Word, a comma separates the name of a style from its other names.
                let wanted = String(name.map { $0 == "," ? ";" : $0 })
                var number = numbers[wanted.lowercased()] ?? 1
                name = wanted
                while !taken.insert(name.lowercased()).inserted {
                    number += 1
                    name = "\(wanted) \(number)"
                }
                numbers[wanted.lowercased()] = number
            }
            var children = [XMLElement("w:name", [("w:val", name)])]
            if let parent = def.parent { children.append(XMLElement("w:basedOn", [("w:val", parent)])) }
            children.append(properties(def))
            if let run = runProperties(def.text, hyperlink: false) { children.append(run) }
            elements.append(XMLElement("w:style", attrs, elements: children))
        }
        styles.install(elements)
    }
}
