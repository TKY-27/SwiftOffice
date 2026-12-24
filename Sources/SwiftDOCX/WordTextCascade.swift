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
    private let levels: [WordResolvedStyle]

    init(sheet: WordResolvedStyleSheet, table: [WordResolvedStyle], paragraph: WordParagraph) {
        self.sheet = sheet
        self.table = table
        self.paragraph = sheet.paragraphChain(for: paragraph)
        levels = (sheet.defaults.map { [$0] } ?? []) + table + self.paragraph
    }

    /// The strongest level's value of a property that simply overrides.
    func inherited<Value>(_ property: KeyPath<WordResolvedStyle, Value?>) -> Value? {
        Self.last(property, in: levels)
    }

    private static func last<Value>(
        _ property: KeyPath<WordResolvedStyle, Value?>,
        in styles: [WordResolvedStyle]
    ) -> Value? {
        for style in styles.reversed() {
            if let value = style[keyPath: property] { return value }
        }
        return nil
    }

    /// ISO/IEC 29500-1 §17.7.3: direct formatting sets a toggle, a document default of "on" holds, and
    /// otherwise the table, paragraph and character styles that turn it on cancel out in pairs.
    private func toggle(
        _ property: KeyPath<WordResolvedStyle, Bool?>,
        direct: Bool?,
        character: [WordResolvedStyle]
    ) -> Bool {
        if let direct { return direct }
        if sheet.defaults?[keyPath: property] == true { return true }
        let paragraphValue = Self.last(property, in: paragraph) ?? false
        let settings = [Self.last(property, in: table) ?? false, paragraphValue, Self.last(property, in: character) ?? false]
        return settings.filter { $0 }.count % 2 == 1
    }

    /// How a run with `format` looks here; no format gives the paragraph's own text style.
    func appearance(of format: WordRunFormat = WordRunFormat(), link: String? = nil) -> WordRunAppearance {
        let character = format.styleID.map { sheet.styleChain(startingAt: $0, readBy: format.source.value?.token) } ?? []
        func value<Value>(_ direct: Value?, _ property: KeyPath<WordResolvedStyle, Value?>) -> Value? {
            direct ?? Self.last(property, in: character) ?? inherited(property)
        }
        let allCaps = toggle(\.isAllCaps, direct: format.isAllCaps, character: character)
        let smallCaps = toggle(\.isSmallCaps, direct: format.isSmallCaps, character: character)

        var size = min(1_638, max(1, value(format.fontSize, \.fontSize) ?? Self.defaultFontSize))
        if smallCaps && !allCaps { size = max(1, size * 0.85) }
        let position = format.verticalPosition == .baseline ? nil : format.verticalPosition
        let offset: Double? = switch value(position, \.verticalPosition) {
        case .superscript: 35
        case .subscript: -20
        case .baseline, nil: nil
        }
        // Word's application default where neither the document nor its styles name a font.
        let latin = value(format.fontName, \.fontName) ?? "Times New Roman"
        // A font set in code is for all scripts, as saving writes it. The model keeps the fonts that a file names for
        // other scripts only where they differ from the Latin one.
        let source = format.source.value
        let isSetInCode = source == nil || format.fontName != source?.original.fontName
        let slots = format.rawFontSlots
        let eastAsian = isSetInCode || slots?.eastAsia != nil || slots?.eastAsiaTheme != nil ? format.fontName : nil
        let complex = isSetInCode || slots?.complexScript != nil || slots?.complexScriptTheme != nil ? format.fontName : nil
        let color = value(format.color, \.color)
        var style = TextStyle(
            fontSize: size,
            isBold: toggle(\.isBold, direct: format.isBold, character: character),
            isItalic: toggle(\.isItalic, direct: format.isItalic, character: character),
            isUnderlined: value(format.isUnderlined, \.isUnderlined) ?? false || link != nil,
            isStrikethrough: toggle(\.isStrikethrough, direct: format.isStrikethrough, character: character),
            color: link != nil && format.color == nil ? .scheme(.hyperlink) : color,
            highlightColor: value(format.highlightColor, \.highlightColor),
            fonts: FontSet(
                latin: latin,
                eastAsian: value(format.eastAsianFontName ?? eastAsian, \.eastAsianFontName) ?? latin,
                complexScript: value(format.complexScriptFontName ?? complex, \.complexScriptFontName) ?? latin
            ),
            characterSpacing: value(format.characterSpacing, \.characterSpacing),
            baselineOffsetPercent: offset
        )
        let scale = WordStyleSheet.characterScale(format.source.value?.properties.first { $0.localName == "w" })
        style.characterScale = value(scale, \.characterScale)
        let own = WordComplexFormat(format)
        var complexStyle = style
        // The size of superscripts and small capitals is relative to that of the run.
        complexStyle.fontSize = min(1_638, max(1, value(own.fontSize, \.complexFontSize) ?? Self.defaultFontSize))
            * (smallCaps && !allCaps ? 0.85 : 1)
        complexStyle.isBold = toggle(\.complexBold, direct: own.bold, character: character)
        complexStyle.isItalic = toggle(\.complexItalic, direct: own.italic, character: character)
        complexStyle.isRightToLeft = value(format.isRightToLeft, \.isRightToLeft)
        complexStyle.fonts.latin = complexStyle.fonts.complexScript
        return WordRunAppearance(
            style: style,
            complexStyle: complexStyle,
            isUppercased: allCaps || smallCaps,
            isHidden: toggle(\.isHidden, direct: format.isHidden, character: character)
        )
    }

    func shading(for paragraph: WordParagraph) -> OfficeColor? {
        if let color = paragraph.shadingColor { return color }
        if paragraph.clearsShading { return nil }
        return levels.last { $0.clearsShading || $0.shadingColor != nil }?.shadingColor
    }

    /// Tab stops of all levels plus the paragraph's own, sorted by position.
    func tabStops(for paragraph: WordParagraph) -> [WordTabStop] {
        var stops: [Double: WordTabStop] = [:]
        for level in levels {
            level.clearedTabStops.forEach { stops[$0] = nil }
            level.tabStops.forEach { stops[$0.position] = $0 }
        }
        paragraph.clearedTabStops.forEach { stops[$0] = nil }
        paragraph.tabStops.forEach { stops[$0.position] = $0 }
        return stops.values.sorted { $0.position < $1.position }
    }
}

/// Size and weight that a run gives complex scripts itself.
private struct WordComplexFormat {
    let fontSize: Double?
    let bold: Bool?
    let italic: Bool?

    init(_ format: WordRunFormat) {
        // The writer gives both kinds of text the same size and weight, so what was changed since reading counts for both.
        let source = format.source.value
        func property(_ name: String) -> SwiftOfficeCore.XMLElement? { source?.properties.first { $0.localName == name } }
        let size = property("szCs")?.attribute(localName: "val").flatMap(Double.init).map { $0 / 2 }
        fontSize = source == nil || format.fontSize != source?.original.fontSize ? format.fontSize : size
        bold = source == nil || format.isBold != source?.original.isBold
            ? format.isBold : property("bCs").map { WordXML.isOn($0) }
        italic = source == nil || format.isItalic != source?.original.isItalic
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
            _ value: KeyPath<WordParagraph, Double?>, _ name: String, _ style: KeyPath<WordResolvedStyle, Double?>,
            _ lines: KeyPath<WordResolvedStyle, Double?>, _ isAutomatic: KeyPath<WordResolvedStyle, Bool?>
        ) -> (points: Double, isAutomatic: Bool) {
            // What was set after loading replaces everything else that the file says about the distance.
            let own = paragraph[keyPath: value]
            if own != source?.original[keyPath: value] { return (max(0, own ?? cascade.inherited(style) ?? 0), false) }
            if spacing?.attribute(localName: name + "Autospacing").map(WordXML.isOn) ?? cascade.inherited(isAutomatic) ?? false {
                return (automatic, true)
            }
            let count = spacing?.attribute(localName: name + "Lines").flatMap(Double.init).map { $0 / 100 } ?? cascade.inherited(lines)
            if let count, count > 0 { return (min(100, count) * gridLine, false) }
            return (max(0, own ?? cascade.inherited(style) ?? 0), false)
        }
        (spacingBefore, isBeforeAutomatic) = distance(
            \.spacingBefore, "before", \.spacingBefore, \.linesBefore, \.hasAutomaticSpaceBefore
        )
        (spacingAfter, isAfterAutomatic) = distance(\.spacingAfter, "after", \.spacingAfter, \.linesAfter, \.hasAutomaticSpaceAfter)
        contextualSpacing = paragraph.hasContextualSpacing ?? cascade.inherited(\.contextualSpacing) ?? false
        widowControl = paragraph.hasWidowControl ?? cascade.inherited(\.widowControl) ?? true
        snapsToGrid = paragraph.directSwitch("snapToGrid") ?? cascade.inherited(\.snapToGrid) ?? true
        hangsPunctuation = paragraph.directSwitch("overflowPunct") ?? cascade.inherited(\.hangsPunctuation) ?? true

        func indent(
            _ direct: Double?,
            _ style: KeyPath<WordResolvedStyle, Double?>,
            _ list: KeyPath<WordNumberingLevel, Double?>
        ) -> Double {
            if let direct { return direct }
            let levelValue = listLevel?[keyPath: list]
            // A list indents its items unless the style that brings the list says otherwise.
            let strongest = cascade.stylesOutranking(list: paragraph.list)
            return strongest.compactMap { $0[keyPath: style] }.last ?? levelValue ?? cascade.inherited(style) ?? 0
        }
        indentLeft = indent(paragraph.indentLeft, \.indentLeft, \.indentLeft)
        indentRight = paragraph.indentRight ?? cascade.inherited(\.indentRight) ?? 0
        firstLineIndent = indent(paragraph.firstLineIndent, \.firstLineIndent, \.firstLineIndent)
    }
}

extension WordTextCascade {
    var inheritedLineSpacing: (Double, WordLineSpacingRule?)? {
        for style in ((sheet.defaults.map { [$0] } ?? []) + table + paragraph).reversed() {
            if let spacing = style.lineSpacing { return (spacing, style.lineSpacingRule) }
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
