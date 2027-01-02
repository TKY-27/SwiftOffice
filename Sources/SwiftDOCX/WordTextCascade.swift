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

    /// `chain` is what the sheet gives as `paragraphChain(for:)`.
    init(sheet: WordResolvedStyleSheet, table: [WordResolvedStyle], chain: [WordResolvedStyle]) {
        (self.sheet, self.table, paragraph) = (sheet, table, chain)
    }

    @inline(__always)
    private func strongest(where matches: (WordResolvedStyle) -> Bool) -> WordResolvedStyle? {
        if let style = paragraph.last(where: matches) { return style }
        if let style = table.last(where: matches) { return style }
        if let defaults = sheet.defaults, matches(defaults) { return defaults }
        return nil
    }

    /// The strongest level's value of a property that simply overrides.
    func inherited<Value>(_ read: (WordResolvedStyle) -> Value?) -> Value? {
        strongest { read($0) != nil }.flatMap(read)
    }

    /// KeyPath overload kept for internal callers outside this file.
    func inherited<Value>(_ property: KeyPath<WordResolvedStyle, Value?>) -> Value? {
        inherited { $0[keyPath: property] }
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
        let tableValue = table.last { read($0) != nil }.flatMap(read) ?? false
        let paragraphValue = paragraph.last { read($0) != nil }.flatMap(read) ?? false
        let characterValue = character.last { read($0) != nil }.flatMap(read) ?? false
        return (tableValue != paragraphValue) != characterValue
    }

    /// What exports without pages show of `appearance(of:)`.
    func emphasis(of format: WordRunFormat = WordRunFormat()) -> WordRunEmphasis {
        let character = format.styleID.map { sheet.styleChain(startingAt: $0, readBy: format.source.value?.token) } ?? []
        var result = WordRunEmphasis(
            isStrikethrough: toggle({ $0.isStrikethrough }, direct: format.isStrikethrough, character: character),
            isHidden: toggle({ $0.isHidden }, direct: format.isHidden, character: character)
        )
        let isRightToLeft = format.isRightToLeft ?? character.last { $0.isRightToLeft != nil }?.isRightToLeft
            ?? inherited { $0.isRightToLeft } ?? false
        if isRightToLeft {
            let own = WordComplexFormat(format)
            result.isBold = toggle({ $0.complexBold }, direct: own.bold, character: character)
            result.isItalic = toggle({ $0.complexItalic }, direct: own.italic, character: character)
        } else {
            result.isBold = toggle({ $0.isBold }, direct: format.isBold, character: character)
            result.isItalic = toggle({ $0.isItalic }, direct: format.isItalic, character: character)
        }
        return result
    }

    /// How a run with `format` looks here; no format gives the paragraph's own text style.
    func appearance(of format: WordRunFormat = WordRunFormat(), link: String? = nil) -> WordRunAppearance {
        let character = format.styleID.map { sheet.styleChain(startingAt: $0, readBy: format.source.value?.token) } ?? []
        @inline(__always)
        func value<Value>(_ direct: Value?, _ read: (WordResolvedStyle) -> Value?) -> Value? {
            if let direct { return direct }
            if let fromChar = character.last(where: { read($0) != nil }).flatMap(read) { return fromChar }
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
        let language = source?.properties.first { $0.localName == "lang" }
        style.language = value(language?.attribute(localName: "val"), { $0.language })
        let own = WordComplexFormat(format)
        var complexStyle = style
        // The size of superscripts and small capitals is relative to that of the run.
        complexStyle.fontSize = min(1_638, max(1, value(own.fontSize, { $0.complexFontSize }) ?? Self.defaultFontSize))
            * (smallCaps && !allCaps ? 0.85 : 1)
        complexStyle.isBold = toggle({ $0.complexBold }, direct: own.bold, character: character)
        complexStyle.isItalic = toggle({ $0.complexItalic }, direct: own.italic, character: character)
        complexStyle.isRightToLeft = value(format.isRightToLeft, { $0.isRightToLeft })
        complexStyle.fonts.latin = complexStyle.fonts.complexScript
        complexStyle.language = value(language?.attribute(localName: "bidi"), { $0.complexLanguage }) ?? style.language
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
        return strongest { $0.clearsShading || $0.shadingColor != nil }?.shadingColor
    }

    /// Tab stops of all levels plus the paragraph's own, sorted by position.
    func tabStops(for paragraph: WordParagraph) -> [WordTabStop] {
        var stops: [Double: WordTabStop] = [:]
        func apply(_ style: WordResolvedStyle) {
            for pos in style.clearedTabStops { stops[pos] = nil }
            for stop in style.tabStops { stops[stop.position] = stop }
        }
        if let defaults = sheet.defaults { apply(defaults) }
        for style in table { apply(style) }
        for style in self.paragraph { apply(style) }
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

struct WordRunEmphasis {
    var isBold = false
    var isItalic = false
    var isStrikethrough = false
    var isHidden = false
}

struct WordRunAppearance {
    let style: TextStyle
    /// For right-to-left runs, and for the letters of complex scripts in others.
    let complexStyle: TextStyle
    /// `w:caps`, or `w:smallCaps`, which is drawn as smaller capitals.
    let isUppercased: Bool
    let isHidden: Bool

    func rendered(_ text: String) -> String {
        let text = SymbolFont.text(text, font: style.fonts.latin)
        return isUppercased ? text.uppercased() : text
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
    /// The distances are automatic: none at the start and end of the text, nor between the items of a list.
    let isBeforeAutomatic: Bool
    let isAfterAutomatic: Bool
    let contextualSpacing: Bool
    let widowControl: Bool
    let snapsToGrid: Bool
    /// `w:overflowPunct`: punctuation may stand in the margin instead of on the next line.
    let hangsPunctuation: Bool
    let indentLeft: Double
    let indentRight: Double
    let firstLineIndent: Double

    init(_ paragraph: WordParagraph, cascade: WordTextCascade, listLevel: WordNumberingLevel?, linePitch: Double? = nil) {
        // Spacing value and rule belong together: a style that sets one replaces both.
        if let direct = paragraph.lineSpacing {
            (lineSpacing, lineSpacingRule) = (direct, paragraph.lineSpacingRule ?? .multiple)
        } else if let (value, rule) = cascade.inheritedLineSpacing {
            (lineSpacing, lineSpacingRule) = (value, rule ?? .multiple)
        } else {
            (lineSpacing, lineSpacingRule) = (1, .multiple)
        }

        let gridLine = linePitch ?? 12
        let automatic = cascade.sheet.layout.addsParagraphSpacing ? 5.0 : 14.0
        let source = paragraph.source.value
        let spacing = source?.firstChild("pPr")?.firstChild(localName: "spacing")
        func distance(
            _ own: Double?, _ originalOwn: Double?, _ name: String,
            _ style: (WordResolvedStyle) -> Double?,
            _ lines: (WordResolvedStyle) -> Double?,
            _ isAutomatic: (WordResolvedStyle) -> Bool?
        ) -> (points: Double, isAutomatic: Bool) {
            // What was set after loading replaces everything else that the file says about the distance.
            if own != originalOwn { return (max(0, own ?? cascade.inherited(style) ?? 0), false) }
            if spacing?.attribute(localName: name + "Autospacing").map(WordXML.isOn) ?? cascade.inherited(isAutomatic) ?? false {
                return (automatic, true)
            }
            let count = spacing?.attribute(localName: name + "Lines").flatMap(Double.init).map { $0 / 100 } ?? cascade.inherited(lines)
            if let count, count > 0 { return (min(100, count) * gridLine, false) }
            return (max(0, own ?? cascade.inherited(style) ?? 0), false)
        }
        (spacingBefore, isBeforeAutomatic) = distance(
            paragraph.spacingBefore, source?.original.spacingBefore, "before",
            { $0.spacingBefore }, { $0.linesBefore }, { $0.hasAutomaticSpaceBefore }
        )
        (spacingAfter, isAfterAutomatic) = distance(
            paragraph.spacingAfter, source?.original.spacingAfter, "after",
            { $0.spacingAfter }, { $0.linesAfter }, { $0.hasAutomaticSpaceAfter }
        )
        contextualSpacing = paragraph.hasContextualSpacing ?? cascade.inherited({ $0.contextualSpacing }) ?? false
        widowControl = paragraph.hasWidowControl ?? cascade.inherited({ $0.widowControl }) ?? true
        snapsToGrid = paragraph.directSwitch("snapToGrid") ?? cascade.inherited({ $0.snapToGrid }) ?? true
        hangsPunctuation = paragraph.directSwitch("overflowPunct") ?? cascade.inherited({ $0.hangsPunctuation }) ?? true

        func indent(
            _ direct: Double?,
            _ style: (WordResolvedStyle) -> Double?,
            _ listValue: Double?
        ) -> Double {
            if let direct { return direct }
            if let fromStrongest = cascade.stylesOutranking(list: paragraph.list).last(where: { style($0) != nil }).flatMap(style) {
                return fromStrongest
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
        guard let style = strongest(where: { $0.lineSpacing != nil }), let spacing = style.lineSpacing else {
            return nil
        }
        return (spacing, style.lineSpacingRule)
    }

    /// Paragraph styles at or above the one whose `w:numPr` put the paragraph in `list`; none when the
    /// paragraph joined the list directly.
    fileprivate func stylesOutranking(list: WordListItem?) -> ArraySlice<WordResolvedStyle> {
        guard let list, let index = paragraph.lastIndex(where: { $0.numbering != nil }),
              paragraph[index].numbering?.numID == list.numberingID else { return [] }
        return paragraph[index...]
    }
}
