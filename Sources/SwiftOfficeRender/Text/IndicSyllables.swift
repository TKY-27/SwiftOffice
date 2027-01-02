import Foundation

/// Reorders the syllables of Devanagari and the scripts related to it, whose blocks are laid out alike: vowels that are
/// drawn before their consonants, an R that becomes a hook on them, and forms below or behind the base consonant
/// (OpenType's "Creating and supporting OpenType fonts" for the Indic scripts).
struct IndicSyllables {
    private let script: ShapingScript
    private let layout: SyllableLayout

    init(_ layout: SyllableLayout) { (self.layout, script) = (layout, layout.script) }

    // MARK: Characters

    /// Letters by their place in the block, which is the same in all of these scripts but for a few.
    static func kind(_ value: UInt32) -> SyllableKind {
        switch value {
        case 0x200C: return .nonJoiner
        case 0x200D: return .joiner
        case 0x9F0: return .ra
        case 0x9F1, 0x9FC, 0xA72, 0xA73, 0xAF9, 0xB71, 0xC80, 0xD54...0xD56, 0xD7A...0xD7F: return .consonant
        case 0x9FE, 0xA70, 0xA71, 0xAFA...0xAFF, 0xC04, 0xCF3, 0x953, 0x954: return .sign
        case 0xA51, 0xD3B, 0xD3C: return .matra
        case 0xA75: return .medial
        case 0xCF1, 0xCF2: return .stacker
        case 0xD4E: return .repha
        case 0xA8E0...0xA8F1, 0x951, 0x952: return .vedic
        case 0xD4F, 0xD58...0xD5E, 0xD70...0xD79, 0x9F2...0x9FF, 0xB72...0xB7F, 0xBF0...0xBFF, 0xC70...0xC7F: return .other
        default: break
        }
        return switch value & 0x7F {
        case 0x00...0x03: .sign
        case 0x30: .ra
        case 0x15...0x39, 0x58...0x5F, 0x78...0x7F: .consonant
        case 0x04...0x14, 0x3D, 0x50, 0x60, 0x61, 0x72...0x77: .vowel
        case 0x3C: .nukta
        case 0x4D: .halant
        case 0x3A, 0x3B, 0x3E...0x4C, 0x4E, 0x4F, 0x55...0x57, 0x62, 0x63: .matra
        case 0x66...0x6F: .placeholder
        default: .other
        }
    }

    /// Where a dependent vowel stands among the parts of its syllable.
    static func place(ofMatra value: UInt32, _ script: ShapingScript) -> SyllablePlace {
        let offset = value & 0x7F
        let drawnFirst: Set<UInt32> = switch script {
        case .devanagari: [0x3F, 0x4E]
        case .bengali: [0x3F, 0x47, 0x48]
        case .gurmukhi, .gujarati: [0x3F]
        case .oriya: [0x47]
        case .tamil, .malayalam: [0x46, 0x47, 0x48]
        default: []
        }
        if drawnFirst.contains(offset) { return .vowelBefore }
        switch script {
        case .devanagari: return .afterBelow
        case .bengali: return [0x3E, 0x40, 0x57].contains(offset) ? .afterPost : .afterBelow
        case .gujarati: return [0x45, 0x47, 0x48].contains(offset) ? .afterBelow : .afterPost
        case .oriya:
            if [0x3F, 0x55, 0x56].contains(offset) { return .afterMain }
            return [0x3E, 0x40, 0x57].contains(offset) ? .afterPost : .afterBelow
        case .tamil: return offset == 0x40 ? .afterBelow : .afterPost
        case .telugu: return [0x43, 0x44].contains(offset) ? .afterBelow : .beforeBelow
        case .kannada: return [0x43, 0x44, 0x55, 0x56].contains(offset) ? .afterBelow : .beforeBelow
        case .malayalam: return [0x3B, 0x3C].contains(offset) ? .afterBelow : .afterPost
        default: return .afterPost
        }
    }

    /// The end of the syllable that starts at `start`.
    static func end(of kinds: [SyllableKind], from start: Int) -> Int {
        var scanner = Scanner(kinds: kinds, position: start)
        scanner.skipSyllable()
        return max(scanner.position, start + 1)
    }

    private struct Scanner {
        let kinds: [SyllableKind]
        var position: Int

        private func has(_ kind: SyllableKind, at offset: Int = 0) -> Bool {
            position + offset < kinds.count && kinds[position + offset] == kind
        }

        private func hasJoiner() -> Bool { has(.joiner) || has(.nonJoiner) }

        @discardableResult
        private mutating func take(_ kinds: SyllableKind...) -> Bool {
            guard kinds.contains(where: { has($0) }) else { return false }
            position += 1
            return true
        }

        mutating func skipSyllable() {
            take(.repha, .stacker)
            if has(.ra), has(.halant, at: 1), has(.vowel, at: 2) { position += 2 }
            if take(.vowel) {
                skipNuktas()
                if take(.joiner) { return }
            } else {
                if take(.consonant, .ra) { take(.joiner) } else { take(.placeholder) }
                skipNuktas()
            }
            skipConsonantsBelow()
            take(.medial)
            if !skipMatras() { skipHalant() }
            skipSigns()
        }

        private mutating func skipNuktas() {
            if take(.nukta) { take(.nukta) }
        }

        /// Up to four further consonants, each behind the sign that kills the vowel of the one before.
        private mutating func skipConsonantsBelow() {
            for _ in 0..<4 {
                let start = position
                if hasJoiner(), has(.halant, at: 1) { position += 1 }
                let isJoined = take(.halant)
                if isJoined, take(.joiner) { take(.nukta) }
                guard isJoined, take(.consonant, .ra) else {
                    position = start
                    return
                }
                take(.joiner)
                skipNuktas()
            }
        }

        private mutating func skipMatras() -> Bool {
            var isFound = false
            while true {
                let start = position
                while hasJoiner() { position += 1 }
                guard take(.matra) else {
                    position = start
                    return isFound
                }
                take(.nukta)
                take(.halant)
                isFound = true
            }
        }

        private mutating func skipHalant() {
            if hasJoiner(), has(.halant, at: 1) { position += 1 }
            guard take(.halant) else { return }
            if take(.joiner) { take(.nukta) } else { take(.nonJoiner) }
        }

        private mutating func skipSigns() {
            if hasJoiner(), has(.sign, at: 1) { position += 1 }
            if take(.sign) {
                take(.sign)
                take(.nonJoiner)
            }
            while take(.vedic) {}
        }
    }

    // MARK: Before the basic features

    /// Finds the base of a syllable, puts its parts in the order of their places and marks what each feature may change.
    func prepare(_ part: inout [ShaperGlyph], isWordStart: Bool) {
        // An R without a hook was written in this way in Kannada before there was another one.
        if script == .kannada, part.count >= 3, part[0].category == .ra, part[1].category == .halant, part[2].category == .joiner {
            part.swapAt(1, 2)
        }
        for index in part.indices where part[index].place == .base { part[index].place = place(ofConsonant: part[index].id) }
        var (base, hasHook) = base(of: part)
        for index in 0..<base { part[index].place = min(.beforeBase, part[index].place) }
        if base < part.count { part[base].place = .base }
        if hasHook { part[0].place = .hook }
        if layout.isOldFont { moveHalantBack(&part, base: base) }
        attachMarks(&part, base: base)

        part = part.enumerated().sorted { ($0.element.place, $0.offset) < ($1.element.place, $1.offset) }.map(\.element)
        base = part.firstIndex { $0.place == .base } ?? part.count
        reverseVowelsBefore(&part)
        setMasks(&part, base: base)
        if isWordStart, part[0].place == .vowelBefore { part[0].mask |= ArabicForm.initial.rawValue }
    }

    /// Whether the font draws a consonant below or behind another one.
    private func place(ofConsonant glyph: UInt16) -> SyllablePlace {
        guard let halant = layout.halant else { return .base }
        func isDrawn(by feature: StaticString) -> Bool {
            layout.wouldSubstitute(feature, [halant, glyph]) || layout.wouldSubstitute(feature, [glyph, halant])
        }
        if isDrawn(by: "blwf") || isDrawn(by: "vatu") { return .below }
        return isDrawn(by: "pstf") || isDrawn(by: "pref") ? .post : .base
    }

    private func base(of part: [ShaperGlyph]) -> (index: Int, hasHook: Bool) {
        var limit = hookLength(part)
        let mayHaveHook = limit > 0
        if mayHaveHook { while limit < part.count, part[limit].category.isJoiner { limit += 1 } }
        var base = mayHaveHook ? 0 : part.count
        var (index, seenBelow) = (part.count, false)
        while index > limit {
            index -= 1
            if part[index].category.isConsonant {
                base = index
                let place = part[index].place
                if place != .below, place != .post || seenBelow { break }
                if place == .below { seenBelow = true }
            } else if index > 0, part[index].category == .joiner, part[index - 1].category == .halant {
                break // asks for the half form
            }
        }
        // Without another consonant, the R is the base.
        return (base, mayHaveHook && (base > 0 || limit > 2))
    }

    /// How many letters at the start of a syllable may turn into the hook of an R.
    private func hookLength(_ part: [ShaperGlyph]) -> Int {
        if script == .malayalam { return part[0].category == .repha ? 1 : 0 }
        guard part.count >= 3, part[0].category == .ra, part[1].category == .halant else { return 0 }
        let isJoined = part[2].category == .joiner
        // Telugu has the hook only where a joiner asks for it.
        guard script == .telugu ? isJoined : !part[2].category.isJoiner else { return 0 }
        let isDrawn = layout.wouldSubstitute("rphf", [part[0].id, part[1].id])
            || (isJoined && layout.wouldSubstitute("rphf", part[0..<3].map(\.id)))
        return isDrawn ? 2 : 0
    }

    /// Fonts for the first version of the specification have the halant behind the consonants below the base.
    private func moveHalantBack(_ part: inout [ShaperGlyph], base: Int) {
        guard base + 1 < part.count, let first = part[(base + 1)...].firstIndex(where: { $0.category == .halant }) else { return }
        let last = part[first...].dropFirst().lastIndex { $0.category.isConsonant || (script == .kannada && $0.category == .halant) }
        guard let last, part[last].category != .halant else { return }
        part.insert(part.remove(at: first), at: last)
    }

    /// Gives marks the place of the letter they belong to.
    private func attachMarks(_ part: inout [ShaperGlyph], base: Int) {
        var place = SyllablePlace.start
        for index in part.indices {
            switch part[index].category {
            case .joiner, .nonJoiner, .nukta, .medial, .halant:
                part[index].place = place
                if part[index].category == .halant, place == .vowelBefore,
                   let other = part[..<index].last(where: { $0.place != .vowelBefore }) { part[index].place = other.place }
            default:
                if part[index].place != .sign { place = part[index].place }
            }
        }
        var last = base
        for index in part.indices where index > base {
            if part[index].category.isConsonant {
                for other in (last + 1)..<max(index, last + 1) where part[other].place < .sign { part[other].place = part[index].place }
                last = index
            } else if part[index].category == .matra {
                last = index
            }
        }
    }

    /// Of several vowels before the base, the last one is drawn first.
    private func reverseVowelsBefore(_ part: inout [ShaperGlyph]) {
        guard let first = part.firstIndex(where: { $0.place == .vowelBefore }),
              let last = part.lastIndex(where: { $0.place == .vowelBefore }), first < last else { return }
        part[first...last].reverse()
        var start = first
        for index in first...last where part[index].category == .matra {
            part[start...index].reverse()
            start = index + 1
        }
    }

    private func setMasks(_ part: inout [ShaperGlyph], base: Int) {
        let hasFormsBelowInFront = !layout.isOldFont && script != .telugu && script != .kannada
        for index in part.indices {
            if part[index].place == .hook { part[index].mask |= SyllableFeature.hook }
            if index < base {
                part[index].mask |= SyllableFeature.half | (hasFormsBelowInFront ? SyllableFeature.below : 0)
            } else if index > base {
                part[index].mask |= SyllableFeature.below | SyllableFeature.above | SyllableFeature.post
            }
        }
        if layout.isOldFont, script == .devanagari, base > 1 {
            // The R that looks like an eyelash.
            for index in 0..<(base - 1) where part[index].category == .ra && part[index + 1].category == .halant
                && (index + 2 == base || part[index + 2].category != .joiner) {
                for position in [index, index + 1] { part[position].mask |= SyllableFeature.below }
            }
        }
        if base + 2 < part.count, let pair = ((base + 1)..<(part.count - 1)).first(where: {
            layout.wouldSubstitute("pref", [part[$0].id, part[$0 + 1].id])
        }) {
            for index in [pair, pair + 1] { part[index].mask |= SyllableFeature.beforeBase }
        }
        for index in part.indices.dropFirst() where part[index].category == .nonJoiner {
            var other = index
            repeat {
                other -= 1
                part[other].mask &= ~SyllableFeature.half
            } while other > 0 && !part[other].category.isConsonant
        }
    }

    // MARK: After the basic features

    /// Moves vowels, hooks and an R before the base to where they are drawn, now that the consonants have their forms.
    func finish(_ part: inout [ShaperGlyph]) {
        for index in part.indices where part[index].id == layout.halant && part[index].isLigated && part[index].isMultiplied {
            part[index].category = .halant
            (part[index].isLigated, part[index].isMultiplied) = (false, false)
        }
        var mayMoveR = true
        var base = finalBase(&part, mayMoveR: &mayMoveR)
        moveVowelsBefore(&part, base: &base)
        moveHook(&part, base: &base)
        if mayMoveR { moveR(&part, base: base) }
    }

    /// Scripts without half forms: what comes before the base is complete, and vowels stand behind it.
    private var hasHalfForms: Bool { script != .malayalam && script != .tamil }

    private func finalBase(_ part: inout [ShaperGlyph], mayMoveR: inout Bool) -> Int {
        let count = part.count
        var base = part.firstIndex { $0.place >= .base } ?? count
        if base < count {
            if base + 1 < count, let r = part[(base + 1)...].firstIndex(where: { $0.mask & SyllableFeature.beforeBase != 0 }),
               !part[r].isMerged {
                // Nothing came of the R, so the base is behind it.
                base = part[r...].firstIndex { $0.shownCategory != .halant } ?? count
                if base < count { part[base].place = .base }
                mayMoveR = false
            }
            if script == .malayalam { base = baseBehindUnformedLetters(&part, base: base) }
            if base > 0, base < count, part[base].place > .base { base -= 1 }
        }
        if base == count, base > 0, part[base - 1].shownCategory == .joiner { base -= 1 }
        if base < count { while base > 0, [.nukta, .halant].contains(part[base].shownCategory) { base -= 1 } }
        return base
    }

    private func baseBehindUnformedLetters(_ part: inout [ShaperGlyph], base: Int) -> Int {
        var (base, index) = (base, base + 1)
        func skipJoiners() { while index < part.count, part[index].shownCategory.isJoiner { index += 1 } }
        while index < part.count {
            skipJoiners()
            guard index < part.count, part[index].shownCategory == .halant else { break }
            index += 1
            skipJoiners()
            if index < part.count, part[index].shownCategory.isConsonant, part[index].place == .below {
                base = index
                part[base].place = .base
            }
            index += 1
        }
        return base
    }

    /// The last halant up to `position` that stayed visible, `0` without one.
    private func visibleHalant(_ part: [ShaperGlyph], upTo position: Int) -> Int {
        var index = position
        while true {
            while index > 0, ![.matra, .halant].contains(part[index].shownCategory) { index -= 1 }
            guard part[index].shownCategory == .halant, part[index].place != .vowelBefore else { return 0 }
            guard index + 1 < part.count, part[index + 1].category == .joiner, index > 0 else { return index }
            index -= 1
        }
    }

    private func moveVowelsBefore(_ part: inout [ShaperGlyph], base: inout Int) {
        guard part.count > 1, base > 0 else { return }
        var target = max(0, base == part.count ? base - 2 : base - 1)
        if hasHalfForms { target = visibleHalant(part, upTo: target) }
        guard target > 0, part[target].place != .vowelBefore else { return }
        for index in (0..<target).reversed() where part[index].place == .vowelBefore {
            part.insert(part.remove(at: index), at: target)
            target -= 1
        }
    }

    private func moveHook(_ part: inout [ShaperGlyph], base: inout Int) {
        guard part.count > 1, part[0].place == .hook, (part[0].category == .repha) != part[0].isMerged else { return }
        let target = hookTarget(part, base: base)
        part.insert(part.remove(at: 0), at: target)
        if base > 0, base <= target { base -= 1 }
    }

    private func hookTarget(_ part: [ShaperGlyph], base: Int) -> Int {
        let count = part.count
        if base > 1, let stroke = part[1..<base].firstIndex(where: { $0.shownCategory == .halant }) {
            return stroke + 1 < base && part[stroke + 1].shownCategory.isJoiner ? stroke + 1 : stroke
        }
        if base < count {
            switch script {
            case .oriya, .malayalam: return part[(base + 1)...].firstIndex { $0.place > .afterMain }.map { $0 - 1 } ?? count - 1
            case .bengali:
                return part[(base + 1)...].firstIndex { [.post, .afterPost, .sign].contains($0.place) }.map { $0 - 1 } ?? count - 1
            default: break
            }
        }
        var target = count - 1
        while target > 0, part[target].place == .sign { target -= 1 }
        // Behind a vowel, a visible sign for its absence goes last.
        if part[target].shownCategory == .halant, base + 1 < target {
            target -= part[(base + 1)..<target].filter { $0.shownCategory == .matra }.count
        }
        return max(0, target)
    }

    private func moveR(_ part: inout [ShaperGlyph], base: Int) {
        guard base + 1 < part.count,
              let index = part[(base + 1)...].firstIndex(where: { $0.mask & SyllableFeature.beforeBase != 0 }),
              part[index].isMerged else { return }
        var target = base
        if hasHalfForms { while target > 0, ![.matra, .halant].contains(part[target - 1].shownCategory) { target -= 1 } }
        if target > 0, part[target - 1].shownCategory == .halant, part[target].shownCategory.isJoiner { target += 1 }
        part.insert(part.remove(at: index), at: target)
    }
}
