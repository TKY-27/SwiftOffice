import Foundation
import SwiftOfficeCore

/// The font and the advances of one text style: the single source for line breaking and for every painter.
package final class OfficeTextFont: @unchecked Sendable {
    /// Advance added where bold has to be imitated by stroking the outline.
    package static let syntheticBoldAdvance = 0.035
    /// Line height in em where the font is unknown.
    package static let standardLineHeight = 1.2
    /// Size of superscript and subscript text relative to the text around it.
    package static let raisedTextScale = 2.0 / 3.0

    package let latinFamily: String
    package let eastAsianFamily: String
    /// Font of Arabic, Hebrew, Thai and other scripts that are shaped.
    package let complexFamily: String
    package let isBold: Bool
    package let isItalic: Bool
    /// Registered or installed Latin font; `nil` means the standard 14 font `baseFont`.
    package let latinFace: SFNTFontFace?
    package let latinFontKey: String
    package let baseFont: String
    /// Stretches a substitute to the average width of the font it stands in for, so that lines break alike.
    package let latinWidthScale: Double
    /// Height of a single-spaced line of the family in em: ascent, descent and line gap.
    package let lineHeight: Double

    let usesSystemFonts: Bool
    /// `latinFace` is missing only if there is no font at all.
    let embedsAllFonts: Bool
    let shapedRuns = ShapedRunCache()
    /// Advances of U+0020...U+017F in em; NaN where the Latin font has no such character.
    let latinAdvances: [Double]
    private let lock = NSLock()
    private var otherAdvances: [Character: Double] = [:]

    init(_ request: OfficeFontRegistry.TextFontRequest, registry: OfficeFontRegistry) {
        latinFamily = request.latin
        eastAsianFamily = request.eastAsian
        complexFamily = request.complexScript
        isBold = request.bold
        isItalic = request.italic
        usesSystemFonts = request.usesSystemFonts
        let family = LatinFontFamily(request.latin)
        let base = family.baseFont(bold: request.bold, italic: request.italic)
        embedsAllFonts = request.embedsAllFonts
        let ownFace = registry.latinFace(for: request, family: family)
        // Takes the place of a standard 14 font, and is set like it, so that lines and pages stay the same.
        let standIn = ownFace == nil && request.embedsAllFonts ? registry.standIn(for: request, family: family) : nil
        let face = ownFace ?? standIn
        baseFont = base
        latinFace = face
        latinFontKey = face.map(OfficeFontRegistry.faceIdentityKey) ?? ""
        latinWidthScale = ownFace == nil ? family.substituteWidthScale(bold: request.bold) : 1
        lineHeight = family.lineHeight ?? ownFace.map {
            min(2.5, max(0.9, Double($0.ascent - $0.descent + $0.lineGap) / Double($0.unitsPerEm)))
        } ?? Self.standardLineHeight
        let scale = latinWidthScale
        let synthetic = request.bold && face?.isBoldFace == false ? Self.syntheticBoldAdvance : 0
        latinAdvances = (0x20...0x17F).map { (scalar: UInt32) -> Double in
            if let face {
                guard let glyph = face.glyphID(for: scalar) else { return .nan }
                return Double(face.advanceWidth(for: glyph)) / Double(face.unitsPerEm) * scale + synthetic
            }
            guard let byte = PDFWinAnsiEncoder.winAnsiByte(scalar: scalar) else { return .nan }
            return Standard14Metrics.advance(byte: byte, baseFont: base) * scale
        }
    }

    /// Advance of a Latin-font character in em, or `nil` when another font has to provide it.
    package func latinAdvance(_ scalar: UInt32) -> Double? {
        guard scalar >= 0x20, scalar <= 0x17F else {
            guard latinFace == nil, let byte = PDFWinAnsiEncoder.winAnsiByte(scalar: scalar) else { return nil }
            return Standard14Metrics.advance(byte: byte, baseFont: baseFont) * latinWidthScale
        }
        let advance = latinAdvances[Int(scalar - 0x20)]
        return advance.isNaN ? nil : advance
    }

    /// Advance in em.
    package func advanceFactor(_ character: Character) -> Double {
        if let ascii = character.asciiValue, let advance = latinAdvance(UInt32(ascii)) { return advance }
        lock.lock()
        defer { lock.unlock() }
        if let known = otherAdvances[character] { return known }
        let advance = PDFFontEmbedder.segmentText(String(character), font: self).reduce(0.0) { $0 + $1.advanceFactorSum }
        if otherAdvances.count >= 4_096 { otherAdvances.removeAll(keepingCapacity: true) }
        otherAdvances[character] = advance
        return advance
    }

    /// The installed or registered font that shows `scalar`, for characters the Latin font does not provide.
    func resolveOther(_ scalar: UInt32, variationSelector: UInt32? = nil) -> OfficeFontRegistry.ResolvedGlyph? {
        let registry = OfficeFontRegistry.shared
        let family = Self.isEastAsian(scalar) ? eastAsianFamily : latinFamily
        let custom = registry.resolveCustomFont(family: family, bold: isBold, italic: isItalic)
        guard usesSystemFonts else {
            guard let custom, custom.allowsEmbedding, variationSelector == nil, let glyph = custom.glyphID(for: scalar)
            else { return nil }
            return .init(font: custom, glyphID: glyph, fontKey: OfficeFontRegistry.faceIdentityKey(custom))
        }
        let primary = custom ?? registry.resolveFont(family: family, bold: isBold, italic: isItalic)
        if let variationSelector {
            return registry.resolveUVSGlyph(
                primary: primary, baseScalar: scalar, variationSelector: variationSelector,
                bold: isBold, italic: isItalic, forEmbedding: true
            )
        }
        return registry.resolveGlyph(primary: primary, scalar: scalar, bold: isBold, italic: isItalic, forEmbedding: true)
    }

    static func isEastAsian(_ v: UInt32) -> Bool {
        (0x1100...0x11FF).contains(v)
            || (0x2E80...0x9FFF).contains(v)
            || (0xAC00...0xD7FF).contains(v)
            || (0xF900...0xFAFF).contains(v)
            || (0xFE10...0xFE6F).contains(v)
            || (0xFF00...0xFFEF).contains(v)
            || (0x20000...0x323AF).contains(v)
    }
}

extension OfficeTextFont {
    package static func resolve(_ style: TextStyle, theme: Theme, usesMajor: Bool = false) -> OfficeTextFont {
        let set = usesMajor ? theme.fonts.major : theme.fonts.minor
        let themeEA = theme.fonts.resolvedEastAsian(major: usesMajor, language: style.language)
        let rawLatin = style.fonts.latin ?? set.latin
        let rawEA = style.fonts.eastAsian ?? themeEA ?? rawLatin
        return OfficeFontRegistry.shared.textFont(.init(
            latin: theme.fonts.resolveTypefaceToken(rawLatin, language: style.language) ?? "Helvetica",
            eastAsian: theme.fonts.resolveTypefaceToken(rawEA, language: style.language) ?? themeEA ?? "Noto Sans CJK JP",
            complexScript: theme.fonts.resolveTypefaceToken(style.fonts.complexScript, language: style.language)
                ?? theme.fonts.resolvedComplexScript(major: usesMajor, language: style.language)
                ?? theme.fonts.resolveTypefaceToken(rawLatin, language: style.language) ?? "Helvetica",
            bold: style.isBold == true,
            italic: style.isItalic == true,
            usesSystemFonts: !PDFFontEmbedder.disableSystemFontFallback,
            embedsAllFonts: PDFFontEmbedder.embedsAllFonts
        ))
    }

    /// Height in points that `style` gives a single-spaced line.
    package static func lineHeight(of style: TextStyle, defaultFontSize: Double = 11) -> Double {
        (style.fontSize ?? defaultFontSize) * resolve(style, theme: .office).lineHeight
    }

    /// Shared advance formula preserving exact left-associative floating-point order.
    @inline(__always)
    static func advanceWidth(factor: Double, baseSize: Double, charScale: Double, tracking: Double) -> Double {
        guard factor > 0 else { return 0 }
        return max(0, factor * baseSize * charScale + tracking)
    }

    /// Advance in points of a character of `style` at the nominal `fontSize`, with tracking.
    package func advance(_ character: Character, style: TextStyle, fontSize: Double, fontScale: Double) -> Double {
        let baseSize = (style.baselineOffsetPercent ?? 0) == 0 ? fontSize : fontSize * Self.raisedTextScale
        return Self.advanceWidth(
            factor: advanceFactor(character),
            baseSize: baseSize,
            charScale: style.characterScale ?? 1,
            tracking: (style.characterSpacing ?? 0) * fontScale
        )
    }
}

// MARK: - Latin families

/// What is known about a Latin font family from its name.
struct LatinFontFamily {
    private enum Kind { case sans, serif, mono }

    private let key: String
    private let kind: Kind

    init(_ name: String) {
        key = name.lowercased().filter { $0.isLetter || $0.isNumber }
        if ["mono", "courier", "consolas", "menlo", "cascadia"].contains(where: key.contains) {
            kind = .mono
        } else if !key.contains("sans"), Self.serifStems.contains(where: key.contains) {
            kind = .serif
        } else {
            kind = .sans
        }
    }

    /// Its advances equal those of a standard 14 font, so it needs no embedding.
    var isStandard14Compatible: Bool { Self.standard14Compatible.contains(key) }

    /// A free font drawn to the same advances.
    var metricClone: String? { Self.metricClones[key] }

    var lineHeight: Double? { Self.lineHeights[key] }

    /// CSS generic family.
    var genericName: String {
        switch kind {
        case .sans: "sans-serif"
        case .serif: "serif"
        case .mono: "monospace"
        }
    }

    func baseFont(bold: Bool, italic: Bool) -> String {
        let (regular, slanted) = switch kind {
        case .sans: ("Helvetica", "Oblique")
        case .serif: ("Times", "Italic")
        case .mono: ("Courier", "Oblique")
        }
        let suffix = (bold ? "Bold" : "") + (italic ? slanted : "")
        guard suffix.isEmpty else { return regular + "-" + suffix }
        return kind == .serif ? "Times-Roman" : regular
    }

    /// Fonts with the advances of `baseFont`, the most common ones first.
    var standIns: [String] {
        switch kind {
        case .sans: ["Arial", "Liberation Sans", "Arimo", "Helvetica", "Nimbus Sans"]
        case .serif: ["Times New Roman", "Liberation Serif", "Tinos", "Times", "Nimbus Roman"]
        case .mono: ["Courier New", "Liberation Mono", "Cousine", "Courier", "Nimbus Mono PS"]
        }
    }

    func substituteWidthScale(bold: Bool) -> Double {
        guard let scale = Self.substituteScales[key] else { return 1 }
        return bold ? scale.bold : scale.regular
    }

    private static let serifStems = [
        "times", "cambria", "georgia", "mincho", "serif", "garamond", "constantia", "century", "antiqua",
        "bookman", "palatino", "baskerville", "caslon", "bodoni", "perpetua", "rockwell", "minion", "tinos", "caladea"
    ]

    private static let standard14Compatible: Set<String> = [
        "helvetica", "arial", "arialmt", "liberationsans", "arimo", "nimbussans", "nimbussansl", "texgyreheros",
        "times", "timesroman", "timesnewroman", "timesnewromanps", "timesnewromanpsmt", "liberationserif", "tinos",
        "nimbusroman", "texgyretermes", "courier", "couriernew", "couriernewpsmt", "liberationmono", "cousine",
        "nimbusmonops", "texgyrecursor"
    ]

    private static let metricClones = [
        "calibri": "Carlito", "cambria": "Caladea", "georgia": "Gelasio", "arialnarrow": "Liberation Sans Narrow"
    ]

    /// Line heights of fonts that are often missing or replaced by a standard 14 font.
    private static let lineHeights: [String: Double] = [
        "arial": 1.15, "arialmt": 1.15, "liberationsans": 1.15, "arimo": 1.15, "arialnarrow": 1.147,
        "timesnewroman": 1.15, "timesnewromanps": 1.15, "timesnewromanpsmt": 1.15, "liberationserif": 1.15, "tinos": 1.15,
        // Apple systems give this font, whose own numbers have no room between lines, 15 % more.
        "times": 1.15, "timesroman": 1.15,
        "couriernew": 1.133, "couriernewpsmt": 1.133, "liberationmono": 1.133, "cousine": 1.133,
        "calibri": 1.221, "calibrilight": 1.221, "candara": 1.221, "constantia": 1.221, "corbel": 1.221,
        "cambria": 1.172, "consolas": 1.171, "aptos": 1.285, "aptosdisplay": 1.285, "aptosnarrow": 1.285,
        "verdana": 1.215, "tahoma": 1.207, "georgia": 1.136, "trebuchetms": 1.161, "garamond": 1.125,
        "century": 1.202, "centuryschoolbook": 1.202, "centurygothic": 1.226, "bookantiqua": 1.243, "bookmanoldstyle": 1.174,
        "franklingothicbook": 1.134, "gillsansmt": 1.16, "palatinolinotype": 1.349, "comicsansms": 1.394,
        "notosans": 1.362, "notoserif": 1.362, "opensans": 1.362, "segoeui": 1.33, "montserrat": 1.219, "roboto": 1.172, "lato": 1.2,
        "franklingothicmedium": 1.133, "lucidasansunicode": 1.537
    ]

    /// Average width relative to the standard 14 font that replaces the family, weighted by English letter frequency.
    private static let substituteScales: [String: (regular: Double, bold: Double)] = [
        "aptos": (0.965, 0.947), "aptosdisplay": (0.965, 0.947), "aptosnarrow": (0.888, 0.857),
        "arialnarrow": (0.82, 0.82), "bookantiqua": (1.098, 1.069), "bookmanoldstyle": (1.218, 1.231),
        "calibri": (0.924, 0.88), "calibrilight": (0.924, 0.88), "cambria": (1.059, 1.073), "cambriamath": (1.059, 1.073),
        "candara": (0.953, 0.901), "century": (1.148, 1.214), "centurygothic": (1.096, 1.019),
        "centuryschoolbook": (1.148, 1.214), "comicsansms": (1.063, 1.056), "consolas": (0.917, 0.917),
        "constantia": (1.076, 1.104), "corbel": (0.926, 0.903), "franklingothicbook": (0.955, 0.955),
        "garamond": (0.968, 0.988), "georgia": (1.093, 1.199), "gillsansmt": (0.927, 0.988),
        "palatinolinotype": (1.098, 1.069), "tahoma": (1.01, 1.068), "trebuchetms": (1.03, 1.003),
        "twcenmt": (0.91, 0.884), "verdana": (1.157, 1.198)
    ]
}

// MARK: - Registry lookup

extension OfficeFontRegistry {
    struct TextFontRequest: Hashable {
        let latin: String
        let eastAsian: String
        let complexScript: String
        let bold: Bool
        let italic: Bool
        let usesSystemFonts: Bool
        let embedsAllFonts: Bool
    }

    fileprivate func latinFace(for request: TextFontRequest, family: LatinFontFamily) -> SFNTFontFace? {
        let (bold, italic) = (request.bold, request.italic)
        if let custom = resolveCustomFont(family: request.latin, bold: bold, italic: italic), custom.allowsEmbedding {
            return custom
        }
        guard request.usesSystemFonts, !family.isStandard14Compatible else { return nil }
        return [request.latin, family.metricClone].lazy.compactMap { $0 }
            .compactMap { self.installedFont(family: $0, bold: bold, italic: italic) }
            .first(where: \.allowsEmbedding)
    }

    /// The font to embed where a standard 14 font would do otherwise: one with the same advances, or else any with letters.
    fileprivate func standIn(for request: TextFontRequest, family: LatinFontFamily) -> SFNTFontFace? {
        let (bold, italic) = (request.bold, request.italic)
        func isUsable(_ face: SFNTFontFace) -> Bool { face.allowsEmbedding && face.glyphID(for: 0x41) != nil }
        for name in [request.latin] + family.standIns {
            if let custom = resolveCustomFont(family: name, bold: bold, italic: italic), isUsable(custom) { return custom }
            if request.usesSystemFonts, let face = installedFont(family: name, bold: bold, italic: italic), isUsable(face) { return face }
        }
        if let custom = registeredFaces.first(where: isUsable) { return custom }
        guard request.usesSystemFonts else { return nil }
        if let face = resolveFont(family: request.latin, bold: bold, italic: italic), isUsable(face) { return face }
        return resolveGlyph(primary: nil, scalar: 0x41, bold: bold, italic: italic, forEmbedding: true)?.font
    }
}
