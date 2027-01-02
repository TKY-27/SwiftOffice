import Foundation

/// What a character does in a syllable of Devanagari, Khmer, Myanmar and the scripts related to them.
enum SyllableKind: UInt8 {
    case other, consonant, ra, vowel, placeholder, stacker, repha, medial
    /// Kills the vowel of the consonant before it, or puts the next one below (Khmer coeng, Myanmar virama).
    case halant
    case nukta, matra, sign, vedic, joiner, nonJoiner
    // Khmer, Myanmar and Sinhala
    case vowelBefore, vowelBelow, medialRa, anusvara, asat, variationSelector

    var isJoiner: Bool { self == .joiner || self == .nonJoiner }

    /// Whether other parts of the syllable can lean on it.
    var isConsonant: Bool { self != .other && rawValue <= SyllableKind.medial.rawValue && self != .repha }
}

/// The order of the parts of a syllable before the font has changed them.
enum SyllablePlace: UInt8, Comparable {
    case start, hook, vowelBefore, beforeBase, base, afterMain, beforeBelow, below, afterBelow, post, afterPost, sign, end

    static func < (one: SyllablePlace, two: SyllablePlace) -> Bool { one.rawValue < two.rawValue }
}

/// Features that only change some parts of a syllable, as bits of `ShaperGlyph.mask` beside those of `ArabicForm`.
enum SyllableFeature {
    static let hook: UInt32 = 1 << 5
    static let half: UInt32 = 1 << 6
    static let below: UInt32 = 1 << 7
    static let above: UInt32 = 1 << 8
    static let post: UInt32 = 1 << 9
    static let beforeBase: UInt32 = 1 << 10
    static let behindRo: UInt32 = 1 << 11

    static let masks: [UInt32: UInt32] = [
        .init(tag: "rphf"): hook, .init(tag: "half"): half, .init(tag: "blwf"): below, .init(tag: "abvf"): above,
        .init(tag: "pstf"): post, .init(tag: "pref"): beforeBase, .init(tag: "cfar"): behindRo
    ]
}

/// Puts the characters of a word in the order in which they are drawn, between the stages of substitutions of its font.
struct SyllableLayout {
    let script: ShapingScript
    /// The font follows the first version of OpenType's rules for Indic scripts.
    let isOldFont: Bool
    let halant: UInt16?
    /// Whether the lookups of a feature change these glyphs when they stand alone.
    let wouldSubstitute: (StaticString, [UInt16]) -> Bool

    init(_ script: ShapingScript, plan: FontLayout.Plan, layout: FontLayout, face: SFNTFontFace) {
        self.script = script
        isOldFont = plan.isOldFont
        let signs: [ShapingScript: UInt32] = [
            .devanagari: 0x94D, .bengali: 0x9CD, .gurmukhi: 0xA4D, .gujarati: 0xACD, .oriya: 0xB4D, .tamil: 0xBCD,
            .telugu: 0xC4D, .kannada: 0xCCD, .malayalam: 0xD4D
        ]
        halant = signs[script].flatMap(face.glyphID)
        wouldSubstitute = { feature, glyphs in
            guard let table = layout.substitution, let lookups = plan.features[.init(tag: feature)] else { return false }
            let alone = glyphs.enumerated().map {
                ShaperGlyph(id: $0.element, cluster: $0.offset, mask: GlyphShaper.allGlyphs, kind: layout.definitions.kind(of: $0.element))
            }
            return lookups.contains { lookup in
                // A change of one glyph on its own says nothing about the pair.
                guard table.lookups.indices.contains(lookup), table.lookups[lookup].type != 1 else { return false }
                var shaper = GlyphShaper(alone, definitions: layout.definitions, isRightToLeft: false)
                shaper.substitute(lookup, mask: GlyphShaper.allGlyphs, in: table)
                return shaper.glyphs.map(\.id) != glyphs
            }
        }
    }

    private static func tags(_ names: String) -> [UInt32] {
        names.split(separator: " ").map { $0.utf8.reduce(0) { $0 << 8 | UInt32($1) } }
    }

    private static let presentation = tags("pres abvs blws psts haln")

    /// The features of a script by stage, behind the one that all scripts start with.
    static func stages(_ script: ShapingScript) -> [[UInt32]] {
        let finalPresentation: [UInt32] = presentation + tags("rlig calt clig liga rclt")
        switch script {
        case .sinhala:
            let single: [[UInt32]] = tags("nukt akhn").map { [$0] }
            let middle: [[UInt32]] = [tags("rphf"), tags("pref"), tags("rkrf abvf blwf half pstf vatu cjct")]
            return single + middle + [finalPresentation]
        case .khmer:
            let base: [UInt32] = tags("pref blwf abvf pstf cfar")
            let tail: [UInt32] = presentation + tags("rlig calt clig")
            return [base, tail]
        case .myanmar:
            let single: [[UInt32]] = tags("rphf pref blwf pstf").map { [$0] }
            return single + [finalPresentation]
        default:
            let single: [[UInt32]] = tags("nukt akhn rphf rkrf pref blwf abvf half pstf vatu cjct").map { [$0] }
            let tail: [UInt32] = tags("init rlig calt clig") + presentation
            return single + [tail]
        }
    }

    /// Features that see the whole word and not only their syllable.
    static let wordFeatures = Set(tags("rlig calt clig liga rclt"))

    // MARK: Characters

    private static func kind(_ value: UInt32, _ script: ShapingScript) -> SyllableKind {
        switch (value, script) {
        case (0x200C, _): .nonJoiner
        case (0x200D, _): .joiner
        case (_, .sinhala): sinhalaKind(value)
        case (_, .khmer): khmerKind(value)
        case (_, .myanmar): myanmarKind(value)
        default: IndicSyllables.kind(value)
        }
    }

    private static func sinhalaKind(_ value: UInt32) -> SyllableKind {
        switch value {
        case 0xDBB: .ra
        case 0xD85...0xDC6: .consonant
        case 0xDCA: .halant
        case 0xDD9, 0xDDB: .vowelBefore
        case 0xD81...0xD83: .sign
        case 0xDCF...0xDDF, 0xDF2, 0xDF3: .matra
        default: .other
        }
    }

    private static func khmerKind(_ value: UInt32) -> SyllableKind {
        switch value {
        case 0x179A: .ra
        case 0x1780...0x17B3: .consonant
        case 0x17D2: .halant
        case 0x17C1...0x17C3: .vowelBefore
        case 0x17B4...0x17D1, 0x17D3, 0x17DD: .matra
        default: .other
        }
    }

    private static func myanmarKind(_ value: UInt32) -> SyllableKind {
        switch value {
        case 0x1004, 0x101B, 0x105A: .ra
        case 0x1039: .halant
        case 0x103A: .asat
        case 0x1031, 0x1084: .vowelBefore
        case 0x102F, 0x1030, 0x1058, 0x1059: .vowelBelow
        case 0x1032, 0x1036: .anusvara
        case 0x103C: .medialRa
        case 0xFE00...0xFE0F: .variationSelector
        case 0x102B...0x1035, 0x1037, 0x1038, 0x103B...0x103E, 0x1056...0x1060, 0x1062...0x1064, 0x1067...0x106D,
             0x1071...0x1074, 0x1082...0x108D, 0x108F, 0x109A...0x109D, 0xAA7B...0xAA7D: .matra
        case 0x1000...0x1049, 0x1050...0x109F, 0xA9E0...0xA9FE, 0xAA60...0xAA7F: .consonant
        default: .other
        }
    }

    private static func place(_ value: UInt32, _ kind: SyllableKind, _ script: ShapingScript) -> SyllablePlace {
        switch kind {
        case .matra where script.isIndic: IndicSyllables.place(ofMatra: value, script)
        case .sign, .vedic: .sign
        case let kind where kind.isConsonant: .base
        default: .end
        }
    }

    /// Invisible characters other than joiners and the variations of Burmese letters.
    static func isIgnored(_ scalar: Unicode.Scalar, _ script: ShapingScript) -> Bool {
        let kind = kind(scalar.value, script)
        return !kind.isJoiner && kind != .variationSelector && TextShaper.isInvisible(scalar)
    }

    typealias Part = (kind: SyllableKind, place: SyllablePlace, syllable: Int)

    /// The characters by kind, and the number of the syllable that each belongs to.
    static func analyze(_ characters: [Unicode.Scalar], _ script: ShapingScript) -> [Part] {
        // Signs without an effect here, such as a selector for emoji, belong to what stands before them.
        let seen = characters.indices.filter { !isIgnored(characters[$0], script) }
        let kinds = seen.map { kind(characters[$0].value, script) }
        var result = Array(repeating: Part(.other, .end, 1), count: characters.count)
        var (start, number) = (0, 0)
        while start < kinds.count {
            let end = script.isIndic ? IndicSyllables.end(of: kinds, from: start) : end(of: kinds, from: start, script)
            number += 1
            for (index, kind) in zip(seen[start..<end], kinds[start..<end]) {
                result[index] = (kind, place(characters[index].value, kind, script), number)
            }
            start = end
        }
        for index in characters.indices.dropFirst() where isIgnored(characters[index], script) {
            result[index].syllable = result[index - 1].syllable
        }
        return result
    }

    /// A letter with all that leans on it. Consonants behind a halant do.
    private static func end(of kinds: [SyllableKind], from start: Int, _ script: ShapingScript) -> Int {
        var end = start + 1
        if script == .myanmar, start + 3 < kinds.count, kinds[start] == .ra, kinds[start + 1] == .asat, kinds[start + 2] == .halant {
            end = start + 3 // kinzi
        }
        while end < kinds.count, kinds[end] != .other {
            let isLetter = kinds[end] == .consonant || kinds[end] == .ra
            let before = kinds[..<end].last { !$0.isJoiner }
            if isLetter, before != .halant || (script != .sinhala && kinds[end - 1] != .halant) { break }
            end += 1
        }
        return end
    }

    /// Vowels with parts on several sides of their consonant as these parts, if the font has them. Khmer has no characters
    /// for the other parts, so its fonts turn the whole vowel into them.
    static func splitVowels(_ characters: inout [(scalar: Unicode.Scalar, source: Int)], script: ShapingScript, has: (UInt32) -> Bool) {
        var index = 0
        while index < characters.count {
            defer { index += 1 }
            let (scalar, source) = characters[index]
            var parts: [Unicode.Scalar] = []
            if script == .khmer, [0x17BE, 0x17BF, 0x17C0, 0x17C4, 0x17C5].contains(scalar.value) {
                parts = ["\u{17C1}", scalar]
            } else if script != .khmer, [.spacingMark, .nonspacingMark].contains(scalar.properties.generalCategory) {
                parts = Array(String(scalar).decomposedStringWithCanonicalMapping.unicodeScalars)
            }
            if scalar.value == 0x9BC, index > 0, characters[index - 1].scalar.value == 0x9AF, has(0x9DF) {
                // Unicode takes this letter apart, but fonts draw it as one.
                characters[index - 1].scalar = "\u{9DF}"
                characters.remove(at: index)
                index -= 1
            }
            guard parts.count > 1, parts.allSatisfy({ has($0.value) }) else { continue }
            characters.replaceSubrange(index...index, with: parts.map { ($0, source) })
            index += parts.count - 1
        }
    }

    // MARK: Order

    /// Changes the order of the glyphs where it has to change before the stage of substitutions with this number.
    func arrange(_ glyphs: inout [ShaperGlyph], beforeStage number: Int) {
        let stages = Self.stages(script).count
        switch script {
        case .sinhala:
            if number == 1 { eachSyllable(&glyphs) { part, _ in markAll(&part) } }
            if number == 4 { noteHook(&glyphs) }
            if number == stages { eachSyllable(&glyphs) { part, _ in orderSinhala(&part) } }
        case .khmer:
            if number == 0 { eachSyllable(&glyphs) { part, _ in orderKhmer(&part) } }
        case .myanmar:
            guard number == 1 else { return }
            eachSyllable(&glyphs) { part, _ in
                orderMyanmar(&part)
                markAll(&part)
            }
        default:
            let indic = IndicSyllables(self)
            if number == 1 { eachSyllable(&glyphs) { indic.prepare(&$0, isWordStart: $1) } }
            if number == stages { eachSyllable(&glyphs) { part, _ in indic.finish(&part) } }
        }
    }

    private func eachSyllable(_ glyphs: inout [ShaperGlyph], _ change: (inout [ShaperGlyph], Bool) -> Void) {
        var result: [ShaperGlyph] = []
        result.reserveCapacity(glyphs.count)
        var start = 0
        while start < glyphs.count {
            var end = start + 1
            while end < glyphs.count, glyphs[end].syllable == glyphs[start].syllable { end += 1 }
            var part = Array(glyphs[start..<end])
            change(&part, start == 0)
            result += part
            start = end
        }
        glyphs = result
    }

    /// What changed places can no longer be told apart by its characters, so that syllable is one unit.
    func joinClusters(_ glyphs: inout [ShaperGlyph]) {
        eachSyllable(&glyphs) { part, _ in
            guard zip(part, part.dropFirst()).contains(where: { $0.cluster > $1.cluster }),
                  let first = part.map(\.cluster).min() else { return }
            for index in part.indices { part[index].cluster = first }
        }
    }

    /// Here the fonts themselves tell which letters a feature changes.
    private func markAll(_ part: inout [ShaperGlyph]) {
        for index in part.indices {
            part[index].mask |= SyllableFeature.half | SyllableFeature.below | SyllableFeature.above | SyllableFeature.post
                | SyllableFeature.beforeBase | (index < 3 || script == .myanmar ? SyllableFeature.hook : 0)
        }
    }

    private func noteHook(_ glyphs: inout [ShaperGlyph]) {
        eachSyllable(&glyphs) { part, _ in
            if part[0].isSubstituted, part[0].isMerged, part[0].category == .ra { part[0].category = .repha }
        }
    }

    /// The hook of an R goes behind the consonants, and vowels that are drawn first before the last complete consonant.
    private func orderSinhala(_ part: inout [ShaperGlyph]) {
        func isBehindBase(_ glyph: ShaperGlyph) -> Bool {
            [.halant, .matra, .sign, .vowelBefore].contains(glyph.shownCategory)
        }
        if part[0].category == .repha, part.count > 1 {
            let target = part.dropFirst().firstIndex(where: isBehindBase).map { $0 - 1 } ?? part.count - 1
            part.insert(part.remove(at: 0), at: target)
        }
        var target = 0
        for index in part.indices {
            if part[index].shownCategory == .halant {
                target = index + 1
            } else if part[index].category == .vowelBefore, target < index {
                part.insert(part.remove(at: index), at: target)
            }
        }
    }

    /// A subscript RO and vowels that are drawn first go before the base.
    private func orderKhmer(_ part: inout [ShaperGlyph]) {
        for index in part.indices.dropFirst() {
            part[index].mask |= SyllableFeature.below | SyllableFeature.above | SyllableFeature.post
        }
        var subscripts = 0
        for index in part.indices.dropFirst() {
            if part[index].category == .halant, subscripts < 3, index + 1 < part.count {
                subscripts += 1
                guard part[index + 1].category == .ra else { continue }
                for position in [index, index + 1] { part[position].mask |= SyllableFeature.beforeBase }
                for position in (index + 2)..<max(part.count, index + 2) { part[position].mask |= SyllableFeature.behindRo }
                let ro = Array(part[index...(index + 1)])
                part.removeSubrange(index...(index + 1))
                part.insert(contentsOf: ro, at: 0)
                subscripts = 3
            } else if part[index].category == .vowelBefore {
                part.insert(part.remove(at: index), at: 0)
            }
        }
    }

    /// The kinzi goes behind the base, a medial RA and vowels that are drawn first before it.
    private func orderMyanmar(_ part: inout [ShaperGlyph]) {
        let isKinzi = part.count > 3 && part[0].category == .ra && part[1].category == .asat && part[2].category == .halant
        let limit = isKinzi ? 3 : 0
        let base = part[limit...].firstIndex { $0.category.isConsonant } ?? limit
        for index in 0..<base { part[index].place = index < limit ? .afterMain : .beforeBase }
        part[base].place = .base
        var place = SyllablePlace.afterMain
        for index in part.indices where index > base {
            switch part[index].category {
            case .medialRa: part[index].place = .beforeBase
            case .vowelBefore: part[index].place = .vowelBefore
            case .variationSelector: part[index].place = part[index - 1].place
            case .vowelBelow where place == .afterMain || place == .below:
                place = .below
                part[index].place = place
            case .anusvara where place == .below: part[index].place = .beforeBelow
            default:
                if place == .below { place = .afterBelow }
                part[index].place = place
            }
        }
        part = part.enumerated().sorted { ($0.element.place, $0.offset) < ($1.element.place, $1.offset) }.map(\.element)
        if let first = part.firstIndex(where: { $0.place == .vowelBefore }),
           let last = part.lastIndex(where: { $0.place == .vowelBefore }) { part[first...last].reverse() }
    }
}
