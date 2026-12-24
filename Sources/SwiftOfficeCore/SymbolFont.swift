/// Characters of fonts that have pictures or Greek letters in the places of Latin letters. Files store them as `F000` plus the
/// place in the font, or the place alone.
package enum SymbolFont {
    /// The font Symbol from `20` and from `A0` on, after the table that Adobe published for it at unicode.org. Parts of large
    /// brackets have characters of their own today, and `F0`, the sign of a company, has none.
    private static let symbol = Array(
        " !∀#∃%&∋()∗+,−./0123456789:;<=>?≅ΑΒΧΔΕΦΓΗΙϑΚΛΜΝΟΠΘΡΣΤΥςΩΞΨΖ[∴]⊥_‾αβχδεφγηιϕκλμνοπθρστυϖωξψζ{|}∼".unicodeScalars
    )
    private static let upperSymbol = Array(
        "€ϒ′≤⁄∞ƒ♣♦♥♠↔←↑→↓°±″≥×∝∂•÷≠≡≈…⏐⎯↵ℵℑℜ℘⊗⊕∅∩∪⊃⊇⊄⊂⊆∈∉∠∇®©™∏√⋅¬∧∨⇔⇐⇑⇒⇓◊⟨®©™∑⎛⎜⎝⎡⎢⎣⎧⎨⎩⎪\u{FFFD}⟩∫⌠⎮⌡⎞⎟⎠⎤⎥⎦⎫⎬⎭".unicodeScalars
    )

    /// The Unicode character for a character of the font Symbol, or `nil` for other fonts and unknown places.
    package static func unicode(_ scalar: Unicode.Scalar, font: String?) -> Unicode.Scalar? {
        guard let font, font.lowercased() == "symbol" else { return nil }
        let place = Int(scalar.value >= 0xF000 && scalar.value <= 0xF0FF ? scalar.value - 0xF000 : scalar.value)
        if symbol.indices.contains(place - 0x20) { return symbol[place - 0x20] }
        guard upperSymbol.indices.contains(place - 0xA0), upperSymbol[place - 0xA0] != "\u{FFFD}" else { return nil }
        return upperSymbol[place - 0xA0]
    }
}
