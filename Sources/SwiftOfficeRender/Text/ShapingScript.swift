import Foundation

/// Scripts whose letters cannot be drawn one by one.
enum ShapingScript: UInt8, Sendable {
    case arabic, hebrew, syriac, thaana, nko
    case thai, lao, khmer, myanmar, tibetan, sinhala
    case devanagari, bengali, gurmukhi, gujarati, oriya, tamil, telugu, kannada, malayalam
    /// Letters of other scripts with marks that Unicode has no combined character for.
    case marked
    /// Digits of right-to-left scripts, which run from left to right.
    case arabicDigits
    /// Scripts whose letters can also be drawn one by one; see `OfficeTextFont.kernedWord`.
    case latin, greek, cyrillic

    var isRightToLeft: Bool { rawValue <= ShapingScript.nko.rawValue }

    /// Letters connect, so that nothing may come between them.
    var isCursive: Bool { self == .arabic || self == .syriac || self == .nko }

    var isIndic: Bool { (ShapingScript.devanagari.rawValue...ShapingScript.malayalam.rawValue).contains(rawValue) }

    /// The parts of a syllable are drawn in another order than they are written in.
    var isSyllabic: Bool { isIndic || self == .sinhala || self == .khmer || self == .myanmar }

    /// Script tags to look for in a font, the best first.
    var tags: [UInt32] {
        let own: [UInt32] = switch self {
        case .arabic, .arabicDigits: [.init(tag: "arab")]
        case .hebrew: [.init(tag: "hebr")]
        case .syriac: [.init(tag: "syrc")]
        case .thaana: [.init(tag: "thaa")]
        case .nko: [.init(tag: "nko ")]
        case .thai: [.init(tag: "thai")]
        case .lao: [.init(tag: "lao ")]
        case .khmer: [.init(tag: "khmr")]
        case .myanmar: [.init(tag: "mym2"), .init(tag: "mymr")]
        case .tibetan: [.init(tag: "tibt")]
        case .sinhala: [.init(tag: "sinh")]
        case .devanagari: [.init(tag: "dev2"), .init(tag: "deva")]
        case .bengali: [.init(tag: "bng2"), .init(tag: "beng")]
        case .gurmukhi: [.init(tag: "gur2"), .init(tag: "guru")]
        case .gujarati: [.init(tag: "gjr2"), .init(tag: "gujr")]
        case .oriya: [.init(tag: "ory2"), .init(tag: "orya")]
        case .tamil: [.init(tag: "tml2"), .init(tag: "taml")]
        case .telugu: [.init(tag: "tel2"), .init(tag: "telu")]
        case .kannada: [.init(tag: "knd2"), .init(tag: "knda")]
        case .malayalam: [.init(tag: "mlm2"), .init(tag: "mlym")]
        case .marked: [.init(tag: "latn"), .init(tag: "cyrl"), .init(tag: "grek")]
        case .latin: [.init(tag: "latn")]
        case .greek: [.init(tag: "grek")]
        case .cyrillic: [.init(tag: "cyrl")]
        }
        return own + [.init(tag: "DFLT"), .init(tag: "dflt")]
    }

    /// Office's fonts for the script, which take over where a document's font lacks it.
    func usualFamilies(isSerif: Bool) -> [String] {
        switch self {
        case .arabic, .arabicDigits, .hebrew: [isSerif ? "Times New Roman" : "Arial"]
        case .thai: ["Tahoma"]
        default: []
        }
    }

    /// Parts of the file names of fonts for the script, for systems whose usual fonts lack it.
    var fontNames: [String] {
        switch self {
        case .arabic, .arabicDigits: ["notosansarabic", "notonaskh", "dejavusans", "arabic", "geezapro", "kacst", "amiri", "tahoma"]
        case .hebrew: ["notosanshebrew", "dejavusans", "hebrew", "arialhb", "tahoma"]
        case .syriac: ["notosanssyriac", "syriac", "estrangelo"]
        case .thaana: ["notosansthaana", "thaana", "mvboli"]
        case .nko: ["notosansnko", "dejavusans", "ebrima"]
        case .thai: ["notosansthai", "loma", "garuda", "tlwg", "thonburi", "thai", "tahoma", "leelawad"]
        case .lao: ["notosanslao", "lao", "phetsarath", "leelawad"]
        case .khmer: ["notosanskhmer", "khmer", "leelawad"]
        case .myanmar: ["notosansmyanmar", "padauk", "myanmar", "mmrtext"]
        case .tibetan: ["notoseriftibetan", "tibetan", "kailasa", "himalaya"]
        case .sinhala: ["notosanssinhala", "sinhala", "iskpota", "nirmala"]
        case .devanagari: ["notosansdevanagari", "lohitdevanagari", "devanagari", "kohinoor", "mangal", "nirmala"]
        case .bengali: ["notosansbengali", "bengali", "bangla", "vrinda", "nirmala"]
        case .gurmukhi: ["notosansgurmukhi", "gurmukhi", "raavi", "nirmala"]
        case .gujarati: ["notosansgujarati", "gujarati", "shruti", "nirmala"]
        case .oriya: ["notosansoriya", "oriya", "kalinga", "nirmala"]
        case .tamil: ["notosanstamil", "tamil", "latha", "nirmala"]
        case .telugu: ["notosanstelugu", "telugu", "gautami", "nirmala"]
        case .kannada: ["notosanskannada", "kannada", "tunga", "nirmala"]
        case .malayalam: ["notosansmalayalam", "malayalam", "kartika", "nirmala"]
        case .marked, .latin, .greek, .cyrillic: []
        }
    }

    /// The script of a character that has to be shaped, or `nil` for all others.
    init?(_ value: UInt32) {
        guard value >= 0x300 else { return nil }
        switch value {
        case 0x300...0x36F, 0x483...0x489, 0x1AB0...0x1AFF, 0x1DC0...0x1DFF, 0x20D0...0x20FF, 0xFE20...0xFE2F: self = .marked
        case 0x591...0x5F4, 0xFB1D...0xFB4F: self = .hebrew
        case 0x61C: return nil
        case 0x660...0x669, 0x6F0...0x6F9: self = .arabicDigits
        case 0x600...0x6FF, 0x750...0x77F, 0x870...0x8FF, 0xFB50...0xFDFF, 0xFE70...0xFEFC: self = .arabic
        case 0x700...0x74F, 0x860...0x86F: self = .syriac
        case 0x780...0x7BF: self = .thaana
        case 0x7C0...0x7FF: self = .nko
        case 0x900...0x97F, 0xA8E0...0xA8FF: self = .devanagari
        case 0x980...0x9FF: self = .bengali
        case 0xA00...0xA7F: self = .gurmukhi
        case 0xA80...0xAFF: self = .gujarati
        case 0xB00...0xB7F: self = .oriya
        case 0xB80...0xBFF: self = .tamil
        case 0xC00...0xC7F: self = .telugu
        case 0xC80...0xCFF: self = .kannada
        case 0xD00...0xD7F: self = .malayalam
        case 0xD80...0xDFF: self = .sinhala
        case 0xE01...0xE3A, 0xE40...0xE5B: self = .thai
        case 0xE80...0xEFF: self = .lao
        case 0xF00...0xFFF: self = .tibetan
        case 0x1000...0x109F, 0xA9E0...0xA9FF, 0xAA60...0xAA7F: self = .myanmar
        case 0x1780...0x17FF: self = .khmer
        default: return nil
        }
    }

    /// The script of a letter that can be drawn on its own.
    init?(alphabetOf value: UInt32) {
        switch value {
        case 0x41...0x5A, 0x61...0x7A, 0xC0...0xD6, 0xD8...0xF6, 0xF8...0x2AF, 0x1E00...0x1EFF, 0x2C60...0x2C7F, 0xA720...0xA7FF:
            self = .latin
        case 0x370...0x3FF, 0x1F00...0x1FFF: self = .greek
        case 0x400...0x482, 0x48A...0x52F, 0x1C80...0x1C8F, 0xA640...0xA69D: self = .cyrillic
        default: return nil
        }
    }

    /// Whether any character of `text` has to be shaped. UTF-8 tells at once for the text of Western languages.
    static func isNeeded(in text: String) -> Bool {
        guard text.utf8.contains(where: { $0 >= 0xCC }) else { return false }
        return text.unicodeScalars.contains { ShapingScript($0.value) != nil }
    }

    /// OpenType tag of a language (BCP 47), for the forms that a font has only for it.
    static func languageTag(_ language: String?) -> UInt32? {
        guard let subtags = language?.lowercased().split(whereSeparator: { $0 == "-" || $0 == "_" }).map(String.init),
              let primary = subtags.first else { return nil }
        guard primary == "zh" else { return languageTags[primary] }
        if subtags.contains("hans") { return .init(tag: "ZHS ") }
        // Hong Kong and Macao write some characters in forms of their own.
        if subtags.contains("hk") || subtags.contains("mo") { return .init(tag: "ZHH ") }
        return subtags.contains("hant") || subtags.contains("tw") ? .init(tag: "ZHT ") : .init(tag: "ZHS ")
    }

    /// From OpenType 1.9's language system tags.
    private static let languageTags: [String: UInt32] = [
        // Arabic and Hebrew scripts
        "ar": .init(tag: "ARA "), "ckb": .init(tag: "KUR "), "fa": .init(tag: "FAR "), "he": .init(tag: "IWR "), "iw": .init(tag: "IWR "),
        "ks": .init(tag: "KSH "), "ku": .init(tag: "KUR "), "ps": .init(tag: "PAS "), "sd": .init(tag: "SND "), "ug": .init(tag: "UYG "),
        "ur": .init(tag: "URD "), "yi": .init(tag: "JII "),
        // South and South East Asia
        "as": .init(tag: "ASM "), "bn": .init(tag: "BEN "), "bo": .init(tag: "TIB "), "gu": .init(tag: "GUJ "), "hi": .init(tag: "HIN "),
        "km": .init(tag: "KHM "), "kn": .init(tag: "KAN "), "kok": .init(tag: "KOK "), "lo": .init(tag: "LAO "), "ml": .init(tag: "MAL "),
        "mr": .init(tag: "MAR "), "my": .init(tag: "BRM "), "ne": .init(tag: "NEP "), "or": .init(tag: "ORI "), "pa": .init(tag: "PAN "),
        "sa": .init(tag: "SAN "), "si": .init(tag: "SNH "), "ta": .init(tag: "TAM "), "te": .init(tag: "TEL "), "th": .init(tag: "THA "),
        // East Asia
        "ja": .init(tag: "JAN "), "ko": .init(tag: "KOR "), "mn": .init(tag: "MNG "), "vi": .init(tag: "VIT "),
        // Latin, Greek and Cyrillic scripts
        "af": .init(tag: "AFK "), "az": .init(tag: "AZE "), "ba": .init(tag: "BSH "), "be": .init(tag: "BEL "), "bg": .init(tag: "BGR "),
        "bs": .init(tag: "BOS "), "ca": .init(tag: "CAT "), "crh": .init(tag: "CRT "), "cs": .init(tag: "CSY "), "cy": .init(tag: "WEL "),
        "da": .init(tag: "DAN "), "de": .init(tag: "DEU "), "el": .init(tag: "ELL "), "en": .init(tag: "ENG "), "es": .init(tag: "ESP "),
        "et": .init(tag: "ETI "), "eu": .init(tag: "EUQ "), "fi": .init(tag: "FIN "), "fr": .init(tag: "FRA "), "ga": .init(tag: "IRI "),
        "gl": .init(tag: "GAL "), "hr": .init(tag: "HRV "), "hu": .init(tag: "HUN "), "hy": .init(tag: "HYE "), "id": .init(tag: "IND "),
        "is": .init(tag: "ISL "), "it": .init(tag: "ITA "), "ka": .init(tag: "KAT "), "kk": .init(tag: "KAZ "), "ky": .init(tag: "KIR "),
        "lt": .init(tag: "LTH "), "lv": .init(tag: "LVI "), "mk": .init(tag: "MKD "), "mo": .init(tag: "MOL "), "ms": .init(tag: "MLY "),
        "mt": .init(tag: "MTS "), "nb": .init(tag: "NOR "), "nl": .init(tag: "NLD "), "nn": .init(tag: "NYN "), "no": .init(tag: "NOR "),
        "pl": .init(tag: "PLK "), "pt": .init(tag: "PTG "), "ro": .init(tag: "ROM "), "ru": .init(tag: "RUS "), "sk": .init(tag: "SKY "),
        "sl": .init(tag: "SLV "), "sq": .init(tag: "SQI "), "sr": .init(tag: "SRB "), "sv": .init(tag: "SVE "), "tg": .init(tag: "TAJ "),
        "tr": .init(tag: "TRK "), "tt": .init(tag: "TAT "), "uk": .init(tag: "UKR "), "uz": .init(tag: "UZB ")
    ]
}

/// How a letter connects to its neighbours (UAX #44, Joining_Type), in the order of `UnicodeTextData.joiningTypeStarts`.
enum ArabicJoiningType: UInt32 {
    case byCategory, right, left, dual, causing, transparent, none

    init(_ scalar: Unicode.Scalar) {
        let known = ArabicJoiningType(rawValue: UnicodeTextData.value(of: scalar.value, in: UnicodeTextData.joiningTypeStarts))
        guard let known, known != .byCategory else {
            let isTransparent: Bool = switch scalar.properties.generalCategory {
            case .nonspacingMark, .enclosingMark, .format: true
            default: false
            }
            self = isTransparent ? .transparent : .none
            return
        }
        self = known
    }

    var joinsNext: Bool { self == .dual || self == .left || self == .causing }
    var joinsPrevious: Bool { self == .dual || self == .right || self == .causing }

    /// The feature that draws each letter: how it connects to the letters beside it, across marks.
    static func forms(of scalars: [Unicode.Scalar], before: Unicode.Scalar?, after: Unicode.Scalar?) -> [ArabicForm] {
        let types = scalars.map(ArabicJoiningType.init)
        var forms = Array(repeating: ArabicForm.none, count: types.count)
        var last = before.map(ArabicJoiningType.init) ?? .none
        var lastIndex: Int?
        for index in types.indices where types[index] != .transparent {
            if last.joinsNext, types[index].joinsPrevious {
                if let lastIndex { forms[lastIndex] = forms[lastIndex] == .final ? .medial : .initial }
                forms[index] = .final
            } else {
                forms[index] = types[index] == .none || types[index] == .causing ? .none : .isolated
            }
            (last, lastIndex) = (types[index], index)
        }
        if let after, let lastIndex, last.joinsNext, last != .causing, ArabicJoiningType(after).joinsPrevious {
            forms[lastIndex] = forms[lastIndex] == .final ? .medial : .initial
        }
        return forms
    }
}

enum ArabicForm: UInt32 {
    case none = 0, isolated = 2, final = 4, medial = 8, initial = 16

    /// Fonts without layout tables may still have the letters in the shapes of the presentation forms.
    static let presentationForms: [UInt32: [ArabicForm: UInt32]] = {
        var result: [UInt32: [ArabicForm: UInt32]] = [:]
        // The block lists the forms of each letter in this order, as far as it has them.
        let order: [ArabicForm] = [.isolated, .final, .initial, .medial]
        var (last, position) = (UInt32(0), 0)
        for value in UInt32(0xFE80)...0xFEF4 {
            guard let scalar = Unicode.Scalar(value) else { continue }
            let letters = String(scalar).precomposedStringWithCompatibilityMapping.unicodeScalars
            guard letters.count == 1, let letter = letters.first?.value else { continue }
            position = letter == last ? position + 1 : 0
            last = letter
            if position < order.count { result[letter, default: [:]][order[position]] = value }
        }
        return result
    }()
}

/// The order that fonts expect marks in where it differs from the canonical one.
enum MarkOrder {
    /// Sorts the marks behind each letter, together with the characters they stand for.
    static func arrange(_ characters: inout [(scalar: Unicode.Scalar, source: Int)], script: ShapingScript) {
        guard script == .arabic || script == .hebrew else { return }
        var index = 0
        while index < characters.count {
            guard rank(characters[index].scalar, script) != nil else { index += 1; continue }
            var end = index
            while end < characters.count, rank(characters[end].scalar, script) != nil { end += 1 }
            if end - index > 1 {
                let marks = characters[index..<end].enumerated().sorted {
                    (rank($0.element.scalar, script) ?? 0, $0.offset) < (rank($1.element.scalar, script) ?? 0, $1.offset)
                }
                characters.replaceSubrange(index..<end, with: marks.map(\.element))
            }
            index = end
        }
    }

    private static func rank(_ scalar: Unicode.Scalar, _ script: ShapingScript) -> Int? {
        let value = Int(scalar.properties.canonicalCombiningClass.rawValue)
        guard value != 0 else { return nil }
        if script == .arabic { return value == 33 ? 26 : value }
        return switch value {
        case 24: 10 // shin dot
        case 25: 11 // sin dot
        case 21: 12 // dagesh
        case 23: 13 // rafe
        case 19: 14 // holam
        case 11...18: value + 4 // vowels
        case 10: 23 // sheva
        case 20: 24 // qubuts
        case 22: 25 // meteg
        default: value + 100
        }
    }
}
