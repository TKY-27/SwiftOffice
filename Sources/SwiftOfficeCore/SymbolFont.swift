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

    /// Wingdings, Wingdings 2, Wingdings 3 and Webdings from `21` to `FF`, after the table in L2/12-368 at unicode.org, with which
    /// Unicode 7 took in their signs. `U+FFFD` stands for places without one, and for the sign of a company.
    private static let pictures: [(font: String, signs: [Unicode.Scalar])] = [
        ("wingdings", """
        🖉✂✁👓🕭🕮🕯🕿✆🖂🖃📪📫📬📭🗀🗁🗎🗏🗐🗄⏳🖮🖰🖲🖳🖴🖫🖬✇✍🖎✌🖏👍👎☜☞☝🖗🖐☺😐☹💣🕱🏳🏱✈☼🌢❄🕆✞🕈✠✡☪☯🕉☸♈♉♊♋♌♍♎♏♐♑♒♓🙰🙵⚫🔾◼🞏🞐❑❒🞟⧫◆❖🞙⌧⮹⌘🏵🏶🙶🙷\u{FFFD}🄋➀➁➂➃➄➅➆➇\
        ➈➉🄌➊➋➌➍➎➏➐➑➒➓🙢🙠🙡🙣🙞🙜🙝🙟∙•⬝⭘🞆🞈🞊🞋🔿▪🞎🟁🟅★🟋🟏🟓🟑⯐⌖⯎⯏⯑✪✰🕐🕑🕒🕓🕔🕕🕖🕗🕘🕙🕚🕛⮰⮱⮲⮳⮴⮵⮶⮷🙪🙫🙕🙔🙗🙖🙐🙑🙒🙓⌫⌦⮘⮚⮙⮛⮈⮊⮉⮋🡨🡪🡩🡫🡬🡭🡯🡮🡸🡺🡹🡻🡼🡽🡿🡾⇦⇨\
        ⇧⇩⬄⇳⬁⬀⬃⬂🢬🢭🗶✓🗷🗹\u{FFFD}
        """),
        ("wingdings 2", """
        🖊🖋🖌🖍✄✀🕾🕽🗅🗆🗇🗈🗉🗊🗋🗌🗍📋🗑🗔🖵🖶🖷🖸🖭🖯🖱🖒🖓🖘🖙🖚🖛👈👉🖜🖝🖞🖟🖠🖡👆👇🖢🖣🖑🗴🗸🗵☑⮽☒⮾⮿🛇⦸🙱🙴🙲🙳‽🙹🙺🙻🙦🙤🙥🙧🙚🙘🙙🙛⓪①②③④⑤⑥⑦⑧⑨⑩⓿❶❷❸❹❺❻❼❽❾❿\u{FFFD}☉🌕☽☾⸿✝🕇🕜🕝\
        🕞🕟🕠🕡🕢🕣🕤🕥🕦🕧🙨🙩⋅🞄⦁●○🞅🞇🞉⊙⦿🞌🞍◾■□🞑🞒🞓🞔▣🞕🞖🞗🞘⬩⬥◇🞚◈🞛🞜🞝🞞⬪⬧◊🞠◖◗⯊⯋⯀⯁⬟⯂⬣⬢⯃⯄🞡🞢🞣🞤🞥🞦🞧🞨🞩🞪🞫🞬🞭🞮🞯🞰🞱🞲🞳🞴🞵🞶🞷🞸🞹🞺🞻🞼🞽🞾🞿🟀🟂🟄🟆🟉🟊✶🟌🟎🟐🟒✹\
        🟃🟇✯🟍🟔⯌⯍※⁂\u{FFFD}\u{FFFD}\u{FFFD}\u{FFFD}\u{FFFD}\u{FFFD}
        """),
        ("wingdings 3", """
        ⭠⭢⭡⭣⭦⭧⭩⭨⭰⭲⭱⭳⭶⭸⭻⭽⭤⭥⭪⭬⭫⭭⭍⮠⮡⮢⮣⮤⮥⮦⮧⮐⮑⮒⮓⮀⮃⭾⭿⮄⮆⮅⮇⮏⮍⮎⮌⭮⭯⎋⌤⌃⌥␣⍽⇪⮸🢠🢡🢢🢣🢤🢥🢦🢧🢨🢩🢪🢫🡐🡒🡑🡓🡔🡕🡗🡖🡘🡙▲▼△▽◀▶◁▷◣◢◤◥🞀🞂🞁\u{FFFD}🞃⯅⯆⯇⯈⮜⮞⮝⮟\
        🠐🠒🠑🠓🠔🠖🠕🠗🠘🠚🠙🠛🠜🠞🠝🠟🠀🠂🠁🠃🠄🠆🠅🠇🠈🠊🠉🠋🠠🠢🠤🠦🠨🠪🠬🢜🢝🢞🢟🠮🠰🠲🠴🠶🠸🠺🠹🠻🢘🢚🢙🢛🠼🠾🠽🠿🡀🡂🡁🡃🡄🡆🡅🡇⮨⮩⮪⮫⮬⮭⮮⮯🡠🡢🡡🡣🡤🡥🡧🡦🡰🡲🡱🡳🡴🡵🡷🡶🢀🢂🢁🢃🢄🢅🢇🢆🢐🢒🢑🢓🢔🢖🢕🢗\
        \u{FFFD}\u{FFFD}\u{FFFD}\u{FFFD}\u{FFFD}\u{FFFD}\u{FFFD}\u{FFFD}\u{FFFD}\u{FFFD}\u{FFFD}\u{FFFD}\u{FFFD}\u{FFFD}\u{FFFD}
        """),
        ("webdings", """
        🕷🕸🕲🕶🏆🎖🖇🗨🗩🗰🗱🌶🎗🙾🙼🗕🗖🗗⏴⏵⏶⏷⏪⏩⏮⏭⏸⏹⏺🗚🗳🛠🏗🏘🏙🏚🏜🏭🏛🏠🏖🏝🛣🔍🏔👁👂🏞🏕🛤🏟🛳🕬🕫🕨🔈🎔🎕🗬🙽🗭🗪🗫⮔✔🚲⬜🛡📦🛱⬛🚑🛈🛩🛰🟈🕴⬤🛥🚔🗘🗙❓🛲🚇🚍⛳⦸⊖🚭🗮⏐🗯🗲\u{FFFD}🚹🚺🛉🛊🚼👽🏋⛷🏂\
        🏌🏊🏄🏍🏎🚘🗠🛢💰🏷💳👪🗡🗢🗣✯🖄🖅🖃🖆🖹🖺🖻🕵🕰🖽🖾📋🗒🗓🕮📚🗞🗟🗃🗂🖼🎭🎜🎘🎙🎧💿🎞📷🎟🎬📽📹📾📻🎚🎛📺💻🖥🖦🖧🕹🎮🕻🕼📟🖁🖀🖨🖩🖿🖪🗜🔒🔓🗝📥📤🕳🌣🌤🌥🌦☁🌨🌧🌩🌪🌬🌫🌜🌡🛋🛏🍽🍸🛎🛍Ⓟ♿🛆🖈🎓🗤🗥🗦🗧\
        🛪🐿🐦🐟🐕🐈🙬🙮🙭🙯🗺🌍🌏🌎🕊
        """)
    ].map { ($0.0, Array($0.1.unicodeScalars)) }

    /// Signs that few fonts have or that are drawn as coloured pictures, each before an older one of the same shape. The names list
    /// of Unicode and the tables of Alan Wood (alanwood.net) name most of them. Signs of another weight or size follow by name.
    private static let lookalikes: [Unicode.Scalar: Unicode.Scalar] = {
        let signs = Array("""
        ⏹◼◾◼⚫●⬛■⬜□⭍↯⭠←⭡↑⭢→⭣↓⭤↔⭥↕⭦↖⭧↗⭨↘⭩↙⭪⇠⭫⇡⭬⇢⭭⇣⭮↻⭯↺⭰⇤⭱⤒⭲⇥⭳⤓⭾↹⮀⇆⮃⇵⮄⇇⮅⇈⮆⇉⮇⇊⮊➲⮏↶⮐⏎⮚➢⮞➤⮠↲⮡↳⮢↰⮣↱⮤⬑⮥⬏⮦⬐⮧⬎⮩➥⮫➦⮸⇬⮹⍓⮽☒⮾⊗\
        ⯀◼⯁⬥⯅▲⯆▼⯇◀⯈▶⯌✦⯎⟡⯏⌑⯐⌖⯑⍰🗴✗🗵☒🗶✘🗷☒🗸✓🗹☑🞄●🞅○🞆○🞇○🞈○🞉○🞊◉🞋◎🞌■🞍■🞎◻🞏□🞐□🞑□🞒□🞓□🞗◆🞘⬩🞙⬥🞞⬪🞟⬧🞡✚🞢✚🞣✚🞤✚🞥✚🞦✚🞧✚🞨✕🞩✕🞪✕🞫✕🞬✕🞭✕🞮✖\
        🞸✱🞻✳🟅✦🟆✦🟋✶🟎✷🟏✴🟑✵🟓✹🡂➧🡐←🡑↑🡒→🡓↓🡔↖🡕↗🡖↘🡗↙🡘↔🡙↕🡠←🡡↑🡢→🡣↓🡤↖🡥↗🡦↘🡧↙🡨←🡩↑🡪→🡫↓🡬↖🡭↗🡮↘🡯↙🡰←🡱↑🡲➔🡳↓🡴↖🡵↗🡶↘🡷↙🡸←🡹↑🡺→🡻↓🡼↖🡽↗🡾↘🡿↙\
        🢀←🢁↑🢂→🢃↓🢄↖🢅↗🢆↘🢇↙🢚➯🢥➩🢧➪🢩➫🢫➬
        """.unicodeScalars)
        return Dictionary(uniqueKeysWithValues: stride(from: 0, to: signs.count, by: 2).map { (signs[$0], signs[$0 + 1]) })
    }()

    private static let places: [Unicode.Scalar: [(font: String, place: UInt32)]] = {
        var result: [Unicode.Scalar: [(font: String, place: UInt32)]] = [:]
        for (font, signs) in pictures {
            for (index, sign) in signs.enumerated() where sign != "\u{FFFD}" {
                result[sign, default: []].append((font, UInt32(0xF021 + index)))
            }
        }
        return result
    }()

    private static func signs(of font: String?) -> [Unicode.Scalar]? {
        // Nearly every font ends here.
        guard let font, let first = font.unicodeScalars.first, first == "W" || first == "w" else { return nil }
        let name = font.lowercased()
        return pictures.first { $0.font == name }?.signs
    }

    /// Whether all characters of a font are pictures, also those that files store as Latin letters.
    package static func isPictureFont(_ font: String?) -> Bool { signs(of: font) != nil }

    /// Leaves text as the file stores it. Searches need that, because replacing works on the letters.
    @TaskLocal package static var keepsLetters = false

    /// What a text in `font` shows: pictures instead of letters in the picture fonts, and Unicode instead of `F0xx` in Symbol.
    /// Letters in Symbol stay, because some of its signs have the place of another one in Unicode. `symbols` is the font that a
    /// slide names for `F0xx` beside the one for letters.
    package static func text(_ text: String, font: String?, symbols: String? = nil) -> String {
        let isPictures = isPictureFont(font)
        guard isPictures || symbols != nil || font?.lowercased() == "symbol", !keepsLetters else { return text }
        return String(String.UnicodeScalarView(text.unicodeScalars.map { scalar in
            guard isPictures || (0xF000...0xF0FF).contains(scalar.value) else { return scalar }
            return unicode(scalar, font: font) ?? (isPictures ? nil : unicode(scalar, font: symbols)) ?? scalar
        }))
    }

    /// The picture fonts with a sign, in small letters, and its place in them: `F000` plus the place.
    package static func fonts(with sign: Unicode.Scalar) -> [(font: String, place: UInt32)] { places[sign] ?? [] }

    /// An older sign of the same shape for one that few fonts have.
    package static func lookalike(_ sign: Unicode.Scalar) -> Unicode.Scalar? { lookalikes[sign] }

    /// Text in a picture font for viewers that draw it with fonts of their own.
    package static func widespread(_ text: String, font: String?) -> String {
        guard isPictureFont(font) else { return text }
        return String(String.UnicodeScalarView(text.unicodeScalars.map { lookalikes[$0] ?? $0 }))
    }

    /// The Unicode character for a character of the font Symbol or a picture font, or `nil` for other fonts and unknown places.
    package static func unicode(_ scalar: Unicode.Scalar, font: String?) -> Unicode.Scalar? {
        let place = Int(scalar.value >= 0xF000 && scalar.value <= 0xF0FF ? scalar.value - 0xF000 : scalar.value)
        if let signs = signs(of: font) {
            return signs.indices.contains(place - 0x21) && signs[place - 0x21] != "\u{FFFD}" ? signs[place - 0x21] : nil
        }
        guard let font, font.lowercased() == "symbol" else { return nil }
        if symbol.indices.contains(place - 0x20) { return symbol[place - 0x20] }
        guard upperSymbol.indices.contains(place - 0xA0), upperSymbol[place - 0xA0] != "\u{FFFD}" else { return nil }
        return upperSymbol[place - 0xA0]
    }
}
