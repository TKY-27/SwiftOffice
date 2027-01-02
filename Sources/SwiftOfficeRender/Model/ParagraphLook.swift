import SwiftOfficeCore

/// What a file says about a paragraph beyond the properties of `ParagraphStyle` (`a:pPr` and the levels of `a:lstStyle`).
/// `nil` is inherited.
package struct ParagraphLook: Sendable {
    /// `a:spcPts` or, in thousandths of a percent, `a:spcPct`.
    package enum Spacing: Sendable {
        case points(Double)
        case percent(Double)

        init?(_ element: SwiftOfficeCore.XMLElement?) {
            func value(_ name: String) -> String? {
                element?.firstChild(localName: name)?.attribute(localName: "val")
            }
            if let points = DrawingMLColorReader.number(value("spcPts")) {
                self = .points(min(max(points / 100, 0), 1_584))
            } else if let percent = DrawingMLColorReader.percentageThousandths(value("spcPct")) {
                self = .percent(min(max(percent / 100_000, 0), 132))
            } else {
                return nil
            }
        }
    }

    package enum BulletSize: Sendable {
        case text
        case percent(Double)
        case points(Double)
    }

    package enum BulletColor: Sendable {
        case text
        case own(OfficeColor)
    }

    package var lineSpacing: Spacing?
    package var spaceBefore: Spacing?
    package var spaceAfter: Spacing?
    /// Points, from `marL` and `indent`. The first line starts at the sum of the two.
    package var margin: Double?
    package var indent: Double?
    package var bulletColor: BulletColor?
    package var bulletSize: BulletSize?
    /// Empty for the font of the text.
    package var bulletFont: String?

    package init() {}

    package init(_ properties: SwiftOfficeCore.XMLElement) {
        lineSpacing = Spacing(properties.firstChild(localName: "lnSpc"))
        spaceBefore = Spacing(properties.firstChild(localName: "spcBef"))
        spaceAfter = Spacing(properties.firstChild(localName: "spcAft"))
        func points(_ name: String) -> Double? {
            // The schema allows 4,032 points.
            properties.attribute(localName: name).flatMap(Int64.init).map { min(max(Double($0) / 12_700, -4_032), 4_032) }
        }
        (margin, indent) = (points("marL"), points("indent"))
        for child in properties.elementChildren {
            let value = child.attribute(localName: "val")
            switch child.localName {
            case "buClrTx": bulletColor = .text
            case "buClr": bulletColor = DrawingMLColorReader.read(child).map(BulletColor.own)
            case "buSzTx": bulletSize = .text
            case "buSzPct":
                bulletSize = DrawingMLColorReader.percentageThousandths(value).map { .percent(min(max($0 / 100_000, 0.25), 4)) }
            case "buSzPts": bulletSize = DrawingMLColorReader.number(value).map { .points(min(max($0 / 100, 1), 4_000)) }
            case "buFontTx": bulletFont = ""
            case "buFont": bulletFont = child.attribute(localName: "typeface")
            default: break
            }
        }
    }

    package mutating func inherit(_ other: Self) {
        lineSpacing = lineSpacing ?? other.lineSpacing
        spaceBefore = spaceBefore ?? other.spaceBefore
        spaceAfter = spaceAfter ?? other.spaceAfter
        margin = margin ?? other.margin
        indent = indent ?? other.indent
        bulletColor = bulletColor ?? other.bulletColor
        bulletSize = bulletSize ?? other.bulletSize
        bulletFont = bulletFont ?? other.bulletFont
    }

    /// Whether it says nothing that would be missing in a text without it.
    package var isPlain: Bool {
        if case .points? = lineSpacing { return false }
        let hasSpace = [spaceBefore, spaceAfter].contains { if case .percent(let share)? = $0 { share > 0 } else { false } }
        return !hasSpace && (margin ?? 0) == 0 && (indent ?? 0) == 0
    }

    package func scaled(by factor: Double) -> Self {
        func scaled(_ spacing: Spacing?) -> Spacing? {
            if case .points(let points)? = spacing { .points(points * factor) } else { spacing }
        }
        var copy = self
        (copy.lineSpacing, copy.spaceBefore, copy.spaceAfter) = (scaled(lineSpacing), scaled(spaceBefore), scaled(spaceAfter))
        (copy.margin, copy.indent) = (margin.map { $0 * factor }, indent.map { $0 * factor })
        if case .points(let points)? = bulletSize { copy.bulletSize = .points(points * factor) }
        return copy
    }
}

extension TextStyle {
    /// A run overrides paragraph defaults one attribute or script at a time, including explicit false values.
    func inheritingRunDefaults(_ defaults: TextStyle, inheritsKumimoji: Bool) -> TextStyle {
        var style = self
        style.fontSize = fontSize ?? defaults.fontSize
        style.isBold = isBold ?? defaults.isBold
        style.isItalic = isItalic ?? defaults.isItalic
        style.isUnderlined = isUnderlined ?? defaults.isUnderlined
        style.isStrikethrough = isStrikethrough ?? defaults.isStrikethrough
        style.color = color ?? defaults.color
        style.highlightColor = highlightColor ?? defaults.highlightColor
        style.fonts.latin = fonts.latin ?? defaults.fonts.latin
        style.fonts.eastAsian = fonts.eastAsian ?? defaults.fonts.eastAsian
        style.fonts.complexScript = fonts.complexScript ?? defaults.fonts.complexScript
        style.fonts.symbol = fonts.symbol ?? defaults.fonts.symbol
        style.language = language ?? defaults.language
        style.characterSpacing = characterSpacing ?? defaults.characterSpacing
        style.baselineOffsetPercent = baselineOffsetPercent ?? defaults.baselineOffsetPercent
        if inheritsKumimoji { style.isKumimoji = defaults.isKumimoji }
        return style
    }
}

// MARK: - Measures that all layouts share

extension ParagraphStyle {
    /// The height of a line whose largest letters have `size` points. Single spacing is 1.2 times that.
    package func lineHeight(of size: Double, scale: Double = 1, reduction: Double = 0) -> Double {
        if lineSpacingMultiple == nil, case .points(let points)? = look?.lineSpacing { return points * scale }
        return size * 1.2 * max((lineSpacingMultiple ?? 1) - reduction, 0.1)
    }

    /// Whether lines have a height in points instead of one that follows the letters.
    package var hasFixedLines: Bool {
        if lineSpacingMultiple == nil, case .points? = look?.lineSpacing { true } else { false }
    }

    /// The space above and below a paragraph whose largest letters have `size` points. A percentage counts from a single
    /// line, as measured in PowerPoint.
    package func space(around size: Double, scale: Double) -> (before: Double, after: Double) {
        func points(_ own: Double?, _ look: ParagraphLook.Spacing?) -> Double {
            if let own { return own * scale }
            return switch look {
            case .points(let points): points * scale
            case .percent(let share): share * size * 1.2
            case nil: 0
            }
        }
        return (points(spacingBefore, look?.spaceBefore), points(spacingAfter, look?.spaceAfter))
    }

    /// Where lines start, and the bullet: distances from the side at which the text begins.
    static let shareAboveText = 0.75

    package func starts(bulletWidth: Double?) -> (margin: Double, first: Double, bullet: Double) {
        let hasBullet = bulletWidth != nil
        // What the package writes for bullets and levels without a place of their own.
        var (margin, indent) = (Double(indentLevel) * 27 + (hasBullet ? 18 : 0), hasBullet ? -18.0 : 0)
        if look?.margin != nil || look?.indent != nil { (margin, indent) = (look?.margin ?? 0, look?.indent ?? 0) }
        let start = max(0, margin + indent), bullet = min(start, max(0, margin))
        // PowerPoint puts text directly behind a bullet that has no room of its own.
        return (max(0, margin), bulletWidth.map { max(margin, start, bullet + $0) } ?? start, bullet)
    }

    /// The bullet beside text of `size` points in the style `text`.
    package func bulletStyle(beside text: TextStyle, size: Double, scale: Double) -> TextStyle {
        var style = text
        style.isUnderlined = false
        style.isStrikethrough = false
        style.highlightColor = nil
        style.baselineOffsetPercent = nil
        if case .character(_, let font?) = bullet { style.fonts = FontSet(latin: font, eastAsian: text.fonts.eastAsian) }
        if case .own(let color)? = look?.bulletColor { style.color = color }
        style.fontSize = switch look?.bulletSize {
        case .percent(let share): size * share
        case .points(let points): points * scale
        case .text, nil: size
        }
        return style
    }
}

extension TextParagraph {
    /// The size of the largest letters.
    package func largestSize(default size: Double) -> Double {
        runs.map { $0.style.fontSize ?? size }.max() ?? endParagraphStyle?.fontSize ?? size
    }
}
