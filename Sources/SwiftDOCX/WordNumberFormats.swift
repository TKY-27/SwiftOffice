import Foundation

extension WordNumberingFormatter {
    /// `value` in a `w:numFmt` (ECMA-376 Part 1 §17.18.59), with Word's own limits ([MS-OI29500] §2.1.548).
    /// Formats that are not listed show digits.
    static func formatNumber(_ value: Int, format: String) -> String {
        let n = max(1, value) // letters, numerals and enclosed forms have no zero
        return letterNumber(n, format) ?? digitNumber(value, atLeastOne: n, format) ?? countingSystem(format).map { counted(value, $0) }
            ?? String(value)
    }

    private static func letterNumber(_ n: Int, _ format: String) -> String? {
        switch format {
        case "lowerRoman": formatRoman(n).lowercased()
        case "upperRoman": formatRoman(n)
        case "lowerLetter": repeated(n, letters(0x61...0x7A))
        case "upperLetter": repeated(n, letters(0x41...0x5A))
        case "arabicAlpha": repeated(n, letters(0x623...0x623, 0x628...0x628, 0x62A...0x63A, 0x641...0x648, 0x64A...0x64A))
        case "arabicAbjad": repeated(n, abjad)
        case "thaiLetters": repeated(n, letters(0xE01...0xE02, 0xE04...0xE04, 0xE07...0xE23, 0xE25...0xE25, 0xE27...0xE2E))
        case "hindiVowels": repeated(n, letters(0x915...0x939))
        case "hindiConsonants": repeated(n, letters(0x905...0x914) + ["\u{905}\u{902}", "\u{905}\u{903}"])
        case "hebrew1": formatHebrew(n)
        case "hebrew2":
            // TAV is added for each time the alphabet was passed.
            n <= 22 * longestRepetition
                ? String(hebrewLetters[(n - 1) % 22]) + String(repeating: "\u{5EA}", count: (n - 1) / 22) : String(n)

        case "aiueo": cyclic(n, letters(0xFF71...0xFF9C, 0xFF66...0xFF66, 0xFF9D...0xFF9D))
        case "aiueoFullWidth": cyclic(n, aiueoChars)
        case "iroha": cyclic(n, irohaHalfWidthChars)
        case "irohaFullWidth": cyclic(n, irohaChars)
        case "ganada": cyclic(n, Array("가나다라마바사아자차카타파하"))
        case "chosung": cyclic(n, Array("ㄱㄴㄷㄹㅁㅂㅅㅇㅈㅊㅋㅌㅍㅎ"))
        case "ideographZodiacTraditional": cyclic(n, celestialStems) + cyclic(n, earthlyBranches)

        default: nil
        }
    }

    private static func digitNumber(_ value: Int, atLeastOne n: Int, _ format: String) -> String? {
        switch format {
        case "decimalZero": (0..<10).contains(value) ? "0\(value)" : String(value)
        case "ordinal": formatOrdinal(n)
        case "numberInDash": "- \(value) -"
        // Chinese counts up to 99 and writes digits from there on.
        case "chineseCounting" where value > 99, "taiwaneseCounting" where value > 99: positional(value, roundZeroDigits)

        case "decimalFullWidth", "decimalFullWidth2": positional(value, letters(0xFF10...0xFF19))
        case "hindiNumbers": positional(value, letters(0x966...0x96F))
        case "thaiNumbers": positional(value, letters(0xE50...0xE59))
        case "ideographDigital", "japaneseDigitalTenThousand": positional(value, kanjiDigits)
        case "taiwaneseDigital": positional(value, roundZeroDigits)
        case "koreanDigital": positional(value, Array("영일이삼사오육칠팔구"))
        case "koreanDigital2": positional(value, Array("零一二三四五六七八九"))

        case "decimalEnclosedCircle": oneOf(n, letters(0x2460...0x2473))
        case "decimalEnclosedCircleChinese": oneOf(n, letters(0x2460...0x2469))
        case "decimalEnclosedFullstop": oneOf(n, letters(0x2488...0x249B))
        case "decimalEnclosedParen": oneOf(n, letters(0x2474...0x2487))
        case "ideographEnclosedCircle": oneOf(n, letters(0x3220...0x3229))
        case "ideographTraditional": oneOf(n, celestialStems)
        case "ideographZodiac": oneOf(n, earthlyBranches)
        default: nil
        }
    }

    private static func countingSystem(_ format: String) -> WordCountingSystem? {
        switch format {
        case "japaneseCounting": WordCountingSystem(digits: kanjiDigits, units: "十百千万", omitsOne: true)
        case "japaneseLegal": WordCountingSystem(digits: Array("〇壱弐参四伍六七八九"), units: "拾百阡萬")
        case "chineseCounting", "taiwaneseCounting": WordCountingSystem(digits: roundZeroDigits, units: "十百千万", omitsOne: true)
        case "chineseCountingThousand":
            WordCountingSystem(digits: Array("零一二三四五六七八九"), units: "十百千万", writesZeros: true)
        case "taiwaneseCountingThousand":
            WordCountingSystem(digits: Array("零一二三四五六七八九"), units: "十百千萬", writesZeros: true)
        case "chineseLegalSimplified":
            WordCountingSystem(digits: Array("零壹贰叁肆伍陆柒捌玖"), units: "拾佰仟萬", writesZeros: true)
        case "ideographLegalTraditional":
            WordCountingSystem(digits: Array("零壹貳參肆伍陸柒捌玖"), units: "拾佰仟萬", writesZeros: true)
        default: nil
        }
    }

    /// A letter repeated more often than this is unreadable, and a file can ask for any number.
    private static let longestRepetition = 30
    private static let kanjiDigits: [Character] = Array("〇一二三四五六七八九")
    private static let aiueoChars: [Character] = Array(
        "アイウエオカキクケコサシスセソタチツテトナニヌネノハヒフヘホマミムメモヤユヨラリルレロワヲン"
    )
    private static let irohaChars: [Character] = Array(
        "イロハニホヘトチリヌルヲワカヨタレソツネナラムウヰノオクヤマケフコエテアサキユメミシヱヒモセスン"
    )
    private static let irohaHalfWidthChars: [Character] = Array(
        "ｲﾛﾊﾆﾎﾍﾄﾁﾘﾇﾙｦﾜｶﾖﾀﾚｿﾂﾈﾅﾗﾑｳヰﾉｵｸﾔﾏｹﾌｺｴﾃｱｻｷﾕﾒﾐｼヱﾋﾓｾｽﾝ"
    )
    private static let roundZeroDigits: [Character] = Array("○一二三四五六七八九")
    private static let celestialStems: [Character] = Array("甲乙丙丁戊己庚辛壬癸")
    private static let earthlyBranches: [Character] = Array("子丑寅卯辰巳午未申酉戌亥")
    private static let hebrewLetters = letters(
        0x5D0...0x5D9, 0x5DB...0x5DC, 0x5DE...0x5DE, 0x5E0...0x5E2, 0x5E4...0x5E4, 0x5E6...0x5EA
    )
    private static let abjad: [Character] = [
        0x623, 0x628, 0x62C, 0x62F, 0x647, 0x648, 0x632, 0x62D, 0x637, 0x64A, 0x643, 0x644, 0x645, 0x646,
        0x633, 0x639, 0x641, 0x635, 0x642, 0x631, 0x634, 0x62A, 0x62B, 0x62E, 0x630, 0x636, 0x638, 0x63A
    ].compactMap { Unicode.Scalar($0).map(Character.init) }

    private static func letters(_ ranges: ClosedRange<UInt32>...) -> [Character] {
        ranges.flatMap { $0.compactMap { Unicode.Scalar($0).map(Character.init) } }
    }

    /// a, b, …, z, aa, bb, …
    private static func repeated(_ n: Int, _ letters: [Character]) -> String {
        let count = (n - 1) / letters.count + 1
        return count <= longestRepetition ? String(repeating: letters[(n - 1) % letters.count], count: count) : String(n)
    }

    /// Starts again after the last letter.
    private static func cyclic(_ n: Int, _ letters: [Character]) -> String { String(letters[(n - 1) % letters.count]) }

    /// Digits behind the last letter.
    private static func oneOf(_ n: Int, _ letters: [Character]) -> String {
        n <= letters.count ? String(letters[n - 1]) : String(n)
    }

    /// The decimal system with other digits.
    private static func positional(_ value: Int, _ digits: [Character]) -> String {
        String(String(value).map { digit in digit.wholeNumberValue.map { digits[$0] } ?? digit })
    }

    /// Numbers written with a sign for each power of ten, in groups of four digits.
    private static func counted(_ value: Int, _ system: WordCountingSystem) -> String {
        guard value > 0 else { return String(system.digits[0]) }
        guard value < 100_000_000 else { return String(value) }
        var result = ""
        var skipsZero = false
        for (group, sign) in [(value / 10_000, String(system.units[3])), (value % 10_000, "")] where group > 0 {
            for (power, unit) in [(1_000, 2), (100, 1), (10, 0), (1, -1)] {
                let digit = group / power % 10
                guard digit > 0 else { skipsZero = !result.isEmpty; continue }
                if skipsZero, system.writesZeros { result.append(system.digits[0]) }
                skipsZero = false
                // 十一, but in Chinese 一百一十一, and 壹拾壹 where it is a matter of law.
                let isBare = digit == 1 && unit >= 0 && (system.omitsOne || (value < 20 && system.units[0] == "十"))
                if !isBare { result.append(system.digits[digit]) }
                if unit >= 0 { result.append(system.units[unit]) }
            }
            result += sign
            skipsZero = false
        }
        return result
    }

    private static func formatHebrew(_ n: Int) -> String {
        guard n < 10_000 else { return String(n) }
        let rest = n % 100
        // 15 and 16 would spell a name of God.
        let end = rest == 15 || rest == 16
            ? [hebrewLetters[8], hebrewLetters[rest - 10]]
            : (rest >= 10 ? [hebrewLetters[8 + rest / 10]] : []) + (rest % 10 > 0 ? [hebrewLetters[rest % 10 - 1]] : [])
        let hundreds = letters(0x5E7...0x5EA, 0x5DA...0x5DA, 0x5DD...0x5DD, 0x5DF...0x5DF, 0x5E3...0x5E3, 0x5E5...0x5E5)
        let start = (n >= 1_000 ? [hebrewLetters[n / 1_000 - 1]] : []) + (n % 1_000 >= 100 ? [hundreds[n / 100 % 10 - 1]] : [])
        return String(start + end)
    }

    private static func formatRoman(_ value: Int) -> String {
        guard value < (longestRepetition + 1) * 1_000 else { return String(value) }
        let table: [(Int, String)] = [
            (1000, "M"), (900, "CM"), (500, "D"), (400, "CD"),
            (100, "C"), (90, "XC"), (50, "L"), (40, "XL"),
            (10, "X"), (9, "IX"), (5, "V"), (4, "IV"), (1, "I")
        ]
        var rem = value
        var out = ""
        for (unit, sym) in table {
            while rem >= unit {
                out += sym
                rem -= unit
            }
        }
        return out
    }

    private static func formatOrdinal(_ n: Int) -> String {
        let mod100 = n % 100
        if (11...13).contains(mod100) { return "\(n)th" }
        switch n % 10 {
        case 1: return "\(n)st"
        case 2: return "\(n)nd"
        case 3: return "\(n)rd"
        default: return "\(n)th"
        }
    }
}

/// How a language writes numbers with signs for ten, hundred, thousand and ten thousand.
private struct WordCountingSystem {
    let digits: [Character]
    let units: [Character]
    /// 百, not 一百.
    let omitsOne: Bool
    /// 一百零一, not 一百一.
    let writesZeros: Bool

    init(digits: [Character], units: String, omitsOne: Bool = false, writesZeros: Bool = false) {
        self.digits = digits
        self.units = Array(units)
        self.omitsOne = omitsOne
        self.writesZeros = writesZeros
    }
}
