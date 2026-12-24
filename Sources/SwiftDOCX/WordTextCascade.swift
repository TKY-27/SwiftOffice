import Foundation
import SwiftOfficeCore
import SwiftOfficeRender

// MARK: - Style Hierarchy Around Text

/// The style levels around a paragraph's text, weakest first: document defaults, table style, paragraph
/// style. Character style and direct formatting come on top per run.
struct WordTextCascade {
    let sheet: WordResolvedStyleSheet
    let table: [WordResolvedStyle]
    let paragraph: [WordResolvedStyle]
    /// Word's size where `w:docDefaults` sets none.
    private static let defaultFontSize = 10.0

    init(sheet: WordResolvedStyleSheet, table: [WordResolvedStyle], paragraph: WordParagraph) {
        self.sheet = sheet
        self.table = table
        self.paragraph = sheet.paragraphChain(for: paragraph)
    }

    /// The strongest level's value of a property that simply overrides.
    func inherited<Value>(_ read: (WordResolvedStyle) -> Value?) -> Value? {
        if let v = Self.last(in: paragraph, read) { return v }
        if let v = Self.last(in: table, read) { return v }
        if let defaults = sheet.defaults { return read(defaults) }
        return nil
    }

    /// KeyPath overload kept for internal callers outside this file.
    func inherited<Value>(_ property: KeyPath<WordResolvedStyle, Value?>) -> Value? {
        inherited { $0[keyPath: property] }
    }

    @inline(__always)
    private static func last<Value>(
        in styles: [WordResolvedStyle],
        _ read: (WordResolvedStyle) -> Value?
    ) -> Value? {
        var idx = styles.count
        while idx > 0 {
            idx -= 1
            if let value = read(styles[idx]) { return value }
        }
        return nil
    }

    /// ISO/IEC 29500-1 §17.7.3: direct formatting sets a toggle, a document default of "on" holds, and
    /// otherwise the table, paragraph and character styles that turn it on cancel out in pairs.
    @inline(__always)
    private func toggle(
        _ read: (WordResolvedStyle) -> Bool?,
        direct: Bool?,
        character: [WordResolvedStyle]
    ) -> Bool {
        if let direct { return direct }
        if let defaults = sheet.defaults, read(defaults) == true { return true }
        let tableValue = Self.last(in: table, read) ?? false
        let paragraphValue = Self.last(in: paragraph, read) ?? false
        let characterValue = Self.last(in: character, read) ?? false
        return (tableValue != paragraphValue) != characterValue
    }

    /// How a run with `format` looks here; no format gives the paragraph's own text style.
    func appearance(of format: WordRunFormat = WordRunFormat(), link: String? = nil) -> WordRunAppearance {
        let character = format.styleID.map { sheet.styleChain(startingAt: $0, readBy: format.source.value?.token) } ?? []
        @inline(__always)
        func value<Value>(_ direct: Value?, _ read: (WordResolvedStyle) -> Value?) -> Value? {
            if let direct { return direct }
            if !character.isEmpty, let c = Self.last(in: character, read) { return c }
            return inherited(read)
        }
        let allCaps = toggle({ $0.isAllCaps }, direct: format.isAllCaps, character: character)
        let smallCaps = toggle({ $0.isSmallCaps }, direct: format.isSmallCaps, character: character)

        var size = min(1_638, max(1, value(format.fontSize, { $0.fontSize }) ?? Self.defaultFontSize))
        if smallCaps && !allCaps { size = max(1, size * 0.85) }
        let position = format.verticalPosition == .baseline ? nil : format.verticalPosition
        let offset: Double? = switch value(position, { $0.verticalPosition }) {
        case .superscript: 35
        case .subscript: -20
        case .baseline, nil: nil
        }
        // Word's application default where neither the document nor its styles name a font.
        let latin = value(format.fontName, { $0.fontName }) ?? "Times New Roman"
        // A font set in code is for all scripts, as saving writes it. The model keeps the fonts that a file names for
        // other scripts only where they differ from the Latin one.
        let source = format.source.value
        let isSetInCode = source == nil || format.fontName != source?.original.fontName
        let slots = format.rawFontSlots
        let eastAsian = isSetInCode || slots?.eastAsia != nil || slots?.eastAsiaTheme != nil ? format.fontName : nil
        let complex = isSetInCode || slots?.complexScript != nil || slots?.complexScriptTheme != nil ? format.fontName : nil
        let color = value(format.color, { $0.color })
        var style = TextStyle(
            fontSize: size,
            isBold: toggle({ $0.isBold }, direct: format.isBold, character: character),
            isItalic: toggle({ $0.isItalic }, direct: format.isItalic, character: character),
            isUnderlined: value(format.isUnderlined, { $0.isUnderlined }) ?? false || link != nil,
            isStrikethrough: toggle({ $0.isStrikethrough }, direct: format.isStrikethrough, character: character),
            color: link != nil && format.color == nil ? .scheme(.hyperlink) : color,
            highlightColor: value(format.highlightColor, { $0.highlightColor }),
            fonts: FontSet(
                latin: latin,
                eastAsian: value(format.eastAsianFontName ?? eastAsian, { $0.eastAsianFontName }) ?? latin,
                complexScript: value(format.complexScriptFontName ?? complex, { $0.complexScriptFontName }) ?? latin
            ),
            characterSpacing: value(format.characterSpacing, { $0.characterSpacing }),
            baselineOffsetPercent: offset
        )
        let scale = source.flatMap { WordStyleSheet.characterScale($0.properties.first { $0.localName == "w" }) }
        style.characterScale = value(scale, { $0.characterScale })
        let own = WordComplexFormat(format)
        var complexStyle = style
        // The size of superscripts and small capitals is relative to that of the run.
        complexStyle.fontSize = min(1_638, max(1, value(own.fontSize, { $0.complexFontSize }) ?? Self.defaultFontSize))
            * (smallCaps && !allCaps ? 0.85 : 1)
        complexStyle.isBold = toggle({ $0.complexBold }, direct: own.bold, character: character)
        complexStyle.isItalic = toggle({ $0.complexItalic }, direct: own.italic, character: character)
        complexStyle.isRightToLeft = value(format.isRightToLeft, { $0.isRightToLeft })
        complexStyle.fonts.latin = complexStyle.fonts.complexScript
        return WordRunAppearance(
            style: style,
            complexStyle: complexStyle,
            isUppercased: allCaps || smallCaps,
            isHidden: toggle({ $0.isHidden }, direct: format.isHidden, character: character)
        )
    }

    func shading(for paragraph: WordParagraph) -> OfficeColor? {
        if let color = paragraph.shadingColor { return color }
        if paragraph.clearsShading { return nil }
        var idx = self.paragraph.count
        while idx > 0 {
            idx -= 1
            if self.paragraph[idx].clearsShading || self.paragraph[idx].shadingColor != nil {
                return self.paragraph[idx].shadingColor
            }
        }
        idx = table.count
        while idx > 0 {
            idx -= 1
            if table[idx].clearsShading || table[idx].shadingColor != nil {
                return table[idx].shadingColor
            }
        }
        if let defaults = sheet.defaults, defaults.clearsShading || defaults.shadingColor != nil {
            return defaults.shadingColor
        }
        return nil
    }

    /// Tab stops of all levels plus the paragraph's own, sorted by position.
    func tabStops(for paragraph: WordParagraph) -> [WordTabStop] {
        var stops: [Double: WordTabStop] = [:]
        func apply(_ style: WordResolvedStyle) {
            for pos in style.clearedTabStops { stops[pos] = nil }
            for stop in style.tabStops { stops[stop.position] = stop }
        }
        if let defaults = sheet.defaults { apply(defaults) }
        for idx in table.indices { apply(table[idx]) }
        for idx in self.paragraph.indices { apply(self.paragraph[idx]) }
        for pos in paragraph.clearedTabStops { stops[pos] = nil }
        for stop in paragraph.tabStops { stops[stop.position] = stop }
        return stops.isEmpty ? [] : stops.values.sorted { $0.position < $1.position }
    }
}

/// Size and weight that a run gives complex scripts itself.
private struct WordComplexFormat {
    let fontSize: Double?
    let bold: Bool?
    let italic: Bool?

    init(_ format: WordRunFormat) {
        // The writer gives both kinds of text the same size and weight, so what was changed since reading counts for both.
        guard let source = format.source.value else {
            fontSize = format.fontSize
            bold = format.isBold
            italic = format.isItalic
            return
        }
        func property(_ name: String) -> SwiftOfficeCore.XMLElement? { source.properties.first { $0.localName == name } }
        let size = property("szCs")?.attribute(localName: "val").flatMap(Double.init).map { $0 / 2 }
        fontSize = format.fontSize != source.original.fontSize ? format.fontSize : size
        bold = format.isBold != source.original.isBold
            ? format.isBold : property("bCs").map { WordXML.isOn($0) }
        italic = format.isItalic != source.original.isItalic
            ? format.isItalic : property("iCs").map { WordXML.isOn($0) }
    }
}

struct WordRunAppearance {
    let style: TextStyle
    /// For right-to-left runs, and for the letters of complex scripts in others.
    let complexStyle: TextStyle
    /// `w:caps`, or `w:smallCaps`, which is drawn as smaller capitals.
    let isUppercased: Bool
    let isHidden: Bool

    func rendered(_ text: String) -> String {
        isUppercased ? text.uppercased() : text
    }

    /// The text cut into runs of one style.
    func runs(of text: String, hyperlink: OfficeHyperlink?) -> [TextRun] {
        if complexStyle.isRightToLeft == true { return [TextRun(text, style: complexStyle, hyperlink: hyperlink)] }
        guard ComplexScript.isPresent(in: text) else { return [TextRun(text, style: style, hyperlink: hyperlink)] }
        var parts: [(text: String, isComplex: Bool)] = []
        for character in text {
            // Spaces go with the letters before them.
            let isComplex = ComplexScript.contains(character) || (character.isWhitespace && parts.last?.isComplex == true)
            if let last = parts.last, last.isComplex == isComplex {
                parts[parts.count - 1].text.append(character)
            } else {
                parts.append((String(character), isComplex))
            }
        }
        return parts.map { TextRun($0.text, style: $0.isComplex ? complexStyle : style, hyperlink: hyperlink) }
    }
}

extension WordParagraph {
    /// A direct `w:pPr` switch the model does not represent.
    func directSwitch(_ name: String) -> Bool? {
        source.value?.firstChild("pPr")?.firstChild(localName: name).map { WordXML.isOn($0) }
    }
}

// MARK: - Paragraph Metrics

/// A paragraph's effective spacing, indents and breaking rules.
struct WordParagraphMetrics {
    let lineSpacing: Double
    let lineSpacingRule: WordLineSpacingRule
    let spacingBefore: Double
    let spacingAfter: Double
    let contextualSpacing: Bool
    let widowControl: Bool
    let snapsToGrid: Bool
    let indentLeft: Double
    let indentRight: Double
    let firstLineIndent: Double

    init(_ paragraph: WordParagraph, cascade: WordTextCascade, listLevel: WordNumberingLevel?) {
        // Spacing value and rule belong together: a style that sets one replaces both.
        if let direct = paragraph.lineSpacing {
            (lineSpacing, lineSpacingRule) = (direct, paragraph.lineSpacingRule ?? .multiple)
        } else if let (value, rule) = cascade.inheritedLineSpacing {
            (lineSpacing, lineSpacingRule) = (value, rule ?? .multiple)
        } else {
            (lineSpacing, lineSpacingRule) = (1, .multiple)
        }

        spacingBefore = max(0, paragraph.spacingBefore ?? cascade.inherited({ $0.spacingBefore }) ?? 0)
        spacingAfter = max(0, paragraph.spacingAfter ?? cascade.inherited({ $0.spacingAfter }) ?? 0)
        contextualSpacing = paragraph.hasContextualSpacing ?? cascade.inherited({ $0.contextualSpacing }) ?? false
        widowControl = paragraph.hasWidowControl ?? cascade.inherited({ $0.widowControl }) ?? true
        snapsToGrid = paragraph.directSwitch("snapToGrid") ?? cascade.inherited({ $0.snapToGrid }) ?? true

        func indent(
            _ direct: Double?,
            _ style: (WordResolvedStyle) -> Double?,
            _ listValue: Double?
        ) -> Double {
            if let direct { return direct }
            let strongest = cascade.stylesOutranking(list: paragraph.list)
            var idx = strongest.endIndex
            while idx > strongest.startIndex {
                idx -= 1
                if let val = style(strongest[idx]) { return val }
            }
            return listValue ?? cascade.inherited(style) ?? 0
        }
        indentLeft = indent(paragraph.indentLeft, { $0.indentLeft }, listLevel?.indentLeft)
        indentRight = paragraph.indentRight ?? cascade.inherited({ $0.indentRight }) ?? 0
        firstLineIndent = indent(paragraph.firstLineIndent, { $0.firstLineIndent }, listLevel?.firstLineIndent)
    }
}

extension WordTextCascade {
    var inheritedLineSpacing: (Double, WordLineSpacingRule?)? {
        var idx = paragraph.count
        while idx > 0 {
            idx -= 1
            if let spacing = paragraph[idx].lineSpacing { return (spacing, paragraph[idx].lineSpacingRule) }
        }
        idx = table.count
        while idx > 0 {
            idx -= 1
            if let spacing = table[idx].lineSpacing { return (spacing, table[idx].lineSpacingRule) }
        }
        if let defaults = sheet.defaults, let spacing = defaults.lineSpacing {
            return (spacing, defaults.lineSpacingRule)
        }
        return nil
    }

    /// Paragraph styles at or above the one whose `w:numPr` put the paragraph in `list`; none when the
    /// paragraph joined the list directly.
    fileprivate func stylesOutranking(list: WordListItem?) -> ArraySlice<WordResolvedStyle> {
        guard let list, let index = paragraph.lastIndex(where: { $0.numbering != nil }),
              paragraph[index].numbering?.numID == list.numberingID else { return [] }
        return paragraph[index...]
    }
}
