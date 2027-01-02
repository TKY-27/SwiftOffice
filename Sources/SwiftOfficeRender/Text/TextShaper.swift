import Foundation

/// Glyphs of one word in the order they are drawn, from left to right, in units of the font.
struct ShapedWord: Sendable {
    struct Glyph: Sendable {
        let id: UInt16
        /// Offset from the pen, which moves by `advance`.
        let x: Int
        let y: Int
        let advance: Int
        /// Index in `clusters`.
        let cluster: Int
    }

    /// Characters that are drawn together, as a range of the scalars given.
    let clusters: [Range<Int>]
    let glyphs: [Glyph]
}

/// The layout tables of a font, read when a script first needs them.
struct FontLayout: Sendable {
    struct Step: Sendable {
        let lookup: Int
        let mask: UInt32
        var staysInSyllable = false
    }

    /// The lookups of a script in the order they are applied.
    struct Plan: Sendable {
        let substitutions: [[Step]]
        /// The lookups of each feature of substitutions.
        let features: [UInt32: [Int]]
        let isOldFont: Bool
        /// Fonts for Zawgyi, whose texts are written in the order they are drawn, have no tables for Myanmar.
        let isOrdered: Bool
        let positions: [Step]
        let hasArabicForms: Bool
        let placesMarks: Bool
    }

    let definitions: GlyphDefinitions
    let substitution: OpenTypeLayoutTable?
    let positioning: OpenTypeLayoutTable?

    init(_ face: SFNTFontFace) {
        definitions = GlyphDefinitions(face.tableData(.init(tag: "GDEF")))
        substitution = OpenTypeLayoutTable(face.tableData(.init(tag: "GSUB")), extensionType: 7)
        positioning = OpenTypeLayoutTable(face.tableData(.init(tag: "GPOS")), extensionType: 9)
    }

    private static let arabicForms: [(tag: UInt32, form: ArabicForm)] = [
        (.init(tag: "isol"), .isolated), (.init(tag: "fina"), .final), (.init(tag: "medi"), .medial), (.init(tag: "init"), .initial)
    ]

    /// Features by stage. Tag 0 stands for the feature that a script cannot do without.
    private static func stages(_ script: ShapingScript) -> [[UInt32]] {
        let basic: [UInt32] = [0, .init(tag: "ccmp"), .init(tag: "locl")]
        let final: [UInt32] = [.init(tag: "liga"), .init(tag: "clig"), .init(tag: "rclt")]
        let ligatures: UInt32 = .init(tag: "rlig"), context: UInt32 = .init(tag: "calt")
        var stages: [[UInt32]] = [basic]
        if script.isCursive {
            for feature in arabicForms { stages.append([feature.tag]) }
            stages.append([ligatures])
            stages.append([context])
            stages.append(final + [UInt32(tag: "mset")])
        } else if script.isSyllabic {
            stages += SyllableLayout.stages(script)
        } else if script != .marked {
            stages.append([ligatures, context] + final)
        }
        return stages
    }

    private static let markFeatures: [UInt32] = [
        0, .init(tag: "abvm"), .init(tag: "blwm"), .init(tag: "mark"), .init(tag: "mkmk")
    ]

    func plan(for script: ShapingScript, language: UInt32?) -> Plan {
        let features = substitution?.features(scripts: script.tags, language: language) ?? [:]
        let masks = Dictionary(uniqueKeysWithValues: Self.arabicForms.map { ($0.tag, $0.form.rawValue) })
            .merging(SyllableFeature.masks) { first, _ in first }
        func steps(_ tags: [UInt32], of features: [UInt32: [Int]]) -> [Step] {
            var merged: [Int: UInt32] = [:]
            for tag in tags {
                for lookup in features[tag] ?? [] { merged[lookup, default: 0] |= masks[tag] ?? GlyphShaper.allGlyphs }
            }
            let ofWord = script.isSyllabic ? Set(tags.filter(SyllableLayout.wordFeatures.contains).flatMap { features[$0] ?? [] }) : []
            return merged.keys.sorted().map {
                Step(lookup: $0, mask: merged[$0] ?? 0, staysInSyllable: script.isSyllabic && !ofWord.contains($0))
            }
        }
        let positions = positioning?.features(scripts: script.tags, language: language) ?? [:]
        let spacing: [UInt32] = script == .marked ? [] : [.init(tag: "curs"), .init(tag: "dist"), .init(tag: "kern")]
        return Plan(
            substitutions: Self.stages(script).map { steps($0, of: features) },
            features: features,
            isOldFont: script.isIndic && script.tags.first { substitution?.hasScript($0) == true } == script.tags[1],
            isOrdered: script != .myanmar || substitution?.hasScript(.init(tag: "mym2")) == true,
            positions: steps(Self.markFeatures + spacing, of: positions),
            hasArabicForms: features.keys.contains(.init(tag: "init")) || features.keys.contains(.init(tag: "fina")),
            placesMarks: positions.keys.contains(.init(tag: "mark"))
        )
    }
}

/// Keeps the layout tables and plans of a face.
final class FontLayoutCache: @unchecked Sendable {
    private struct Key: Hashable {
        let script: ShapingScript
        let language: UInt32?
    }

    private let lock = NSLock()
    private var layout: FontLayout?
    private var plans: [Key: FontLayout.Plan] = [:]

    /// Whether the font has layout tables for the script itself.
    func hasScript(_ script: ShapingScript, in face: SFNTFontFace) -> Bool {
        let layout = plan(of: face, script: script, language: nil).0
        return script.tags.dropLast(2).contains { tag in
            layout.substitution?.hasScript(tag) == true || layout.positioning?.hasScript(tag) == true
        }
    }

    func plan(of face: SFNTFontFace, script: ShapingScript, language: UInt32?) -> (FontLayout, FontLayout.Plan) {
        lock.lock()
        defer { lock.unlock() }
        let known = layout ?? FontLayout(face)
        layout = known
        // Languages are a fixed few, see `ShapingScript.languageTag`.
        let key = Key(script: script, language: language)
        let plan = plans[key] ?? known.plan(for: script, language: language)
        plans[key] = plan
        return (known, plan)
    }
}

enum TextShaper {
    /// Longer words are shaped in parts, which bounds the work for text without any spaces.
    static let longestWord = 256

    /// The word in `face`, or `nil` if the font lacks one of its letters.
    /// `before` and `after` are the characters beside it, which decide how its outer letters connect.
    static func shape(
        _ scalars: [Unicode.Scalar], face: SFNTFontFace, script: ShapingScript, language: UInt32?,
        before: Unicode.Scalar?, after: Unicode.Scalar?
    ) -> ShapedWord? {
        let (layout, plan) = face.layoutCache.plan(of: face, script: script, language: language)
        var characters = scalars.enumerated().map { (scalar: $0.element, source: $0.offset) }
        MarkOrder.arrange(&characters, script: script)
        if script == .thai || script == .lao { splitVowelAm(&characters) }
        if script.isSyllabic { SyllableLayout.splitVowels(&characters, script: script) { face.glyphID(for: $0) != nil } }
        let parts = script.isSyllabic ? SyllableLayout.analyze(characters.map(\.scalar), script) : []

        let forms = script.isCursive ? ArabicJoiningType.forms(of: characters.map(\.scalar), before: before, after: after) : []
        var glyphs: [ShaperGlyph] = []
        glyphs.reserveCapacity(characters.count)
        for (index, character) in characters.enumerated() {
            let form = forms.isEmpty ? .none : forms[index]
            var value = character.scalar.value
            if form != .none, !plan.hasArabicForms, let drawn = ArabicForm.presentationForms[value]?[form],
               face.glyphID(for: drawn) != nil { value = drawn }
            let isHidden = isInvisible(character.scalar)
            // In syllables, joiners decide about forms even where the font has no glyph for them.
            guard let id = face.glyphID(for: value) ?? (isHidden && script.isSyllabic ? 0 : nil) else {
                if isHidden { continue }
                return nil
            }
            if isHidden, !script.isSyllabic || SyllableLayout.isIgnored(character.scalar, script) { continue }
            let kind = layout.definitions.hasClasses ? layout.definitions.kind(of: id) : kind(of: character.scalar)
            var glyph = ShaperGlyph(id: id, cluster: character.source, mask: GlyphShaper.allGlyphs | form.rawValue, kind: kind)
            if script.isSyllabic { (glyph.category, glyph.place, glyph.syllable) = parts[index] }
            glyphs.append(glyph)
        }

        var shaper = GlyphShaper(glyphs, definitions: layout.definitions, isRightToLeft: script.isRightToLeft)
        let syllables = script.isSyllabic && plan.isOrdered ? SyllableLayout(script, plan: plan, layout: layout, face: face) : nil
        for (number, stage) in plan.substitutions.enumerated() {
            syllables?.arrange(&shaper.glyphs, beforeStage: number)
            guard let table = layout.substitution else { continue }
            for step in stage { shaper.substitute(step.lookup, mask: step.mask, staysInSyllable: step.staysInSyllable, in: table) }
        }
        if script.isSyllabic {
            shaper.glyphs.removeAll { !$0.isSubstituted && ($0.category.isJoiner || $0.category == .variationSelector) }
            syllables?.joinClusters(&shaper.glyphs)
        }
        for index in shaper.glyphs.indices { shaper.glyphs[index].advance = face.advanceWidth(for: shaper.glyphs[index].id) }
        // Fonts for these scripts move marks by their advance, so it is gone before, or stays.
        if script == .sinhala || script == .myanmar { shaper.zeroMarks() }
        if let table = layout.positioning {
            for step in plan.positions { shaper.position(step.lookup, mask: step.mask, in: table) }
        }
        shaper.finishPositions(zeroesMarks: !script.isIndic && script != .khmer)
        if !plan.placesMarks, script.isRightToLeft { centerMarks(&shaper.glyphs, face: face) }
        return word(shaper.glyphs, count: scalars.count, isRightToLeft: script.isRightToLeft)
    }

    /// The characters that `face` cannot show, and with them the rest of their syllable, which has to be in one font.
    static func missing(_ scalars: [Unicode.Scalar], owners: [Int], in face: SFNTFontFace, script: ShapingScript) -> Set<Int> {
        var missing = Set<Int>()
        for (scalar, owner) in zip(scalars, owners) where face.glyphID(for: scalar.value) == nil && !isInvisible(scalar) {
            var parts = [(scalar: scalar, source: 0)]
            if script.isSyllabic { SyllableLayout.splitVowels(&parts, script: script) { face.glyphID(for: $0) != nil } }
            if parts.count == 1 { missing.insert(owner) }
        }
        guard script.isSyllabic, !missing.isEmpty else { return missing }
        let syllables = SyllableLayout.analyze(scalars, script).map(\.syllable)
        let broken = Set(syllables.indices.filter { missing.contains(owners[$0]) }.map { syllables[$0] })
        return Set(syllables.indices.filter { broken.contains(syllables[$0]) }.map { owners[$0] })
    }

    /// Joiners and variation selectors have an effect but no picture.
    static func isInvisible(_ scalar: Unicode.Scalar) -> Bool {
        OfficeFontRegistry.isZeroWidthIgnorable(scalar.value) || BidirectionalText.isControl(scalar.value) || scalar.value == 0x34F
    }

    private static func kind(of scalar: Unicode.Scalar) -> Int {
        switch scalar.properties.generalCategory {
        case .nonspacingMark, .enclosingMark: GlyphDefinitions.mark
        default: 1
        }
    }

    /// Thai and Lao fonts draw the vowel AM as a ring over the letter, below any tone mark, and a stroke behind it.
    private static func splitVowelAm(_ characters: inout [(scalar: Unicode.Scalar, source: Int)]) {
        var index = 0
        while index < characters.count {
            let value = characters[index].scalar.value
            guard value == 0xE33 || value == 0xEB3, let ring = Unicode.Scalar(value + 0x1A), let stroke = Unicode.Scalar(value - 1) else {
                index += 1
                continue
            }
            var start = index
            func isAbove(_ value: UInt32) -> Bool {
                let thai = value & ~0x80
                return (0xE34...0xE37).contains(thai) || (0xE47...0xE4E).contains(thai) || thai == 0xE31
            }
            while start > 0, isAbove(characters[start - 1].scalar.value) { start -= 1 }
            // All of them are one unit from here on.
            let source = characters[start].source
            for mark in start..<index { characters[mark].source = source }
            characters[index] = (stroke, source)
            characters.insert((ring, source), at: start)
            index += 2
        }
    }

    /// Fonts without positions for marks: puts them over the middle of their letter.
    private static func centerMarks(_ glyphs: inout [ShaperGlyph], face: SFNTFontFace) {
        var base: Int?
        for index in glyphs.indices {
            guard glyphs[index].kind == GlyphDefinitions.mark else { base = index; continue }
            guard let base, let mark = middle(of: glyphs[index].id, face), let letter = middle(of: glyphs[base].id, face) else { continue }
            // The mark is drawn before its letter, with the pen in the same place.
            glyphs[index].x = letter - mark
        }
    }

    private static func middle(of glyph: UInt16, _ face: SFNTFontFace) -> Int? {
        var (low, high) = (Double.infinity, -Double.infinity)
        for segment in face.outlineSegments(for: glyph) ?? [] {
            switch segment {
            case .moveTo(let x, _), .lineTo(let x, _), .quadTo(_, _, let x, _), .cubicTo(_, _, _, _, let x, _):
                (low, high) = (min(low, x), max(high, x))
            case .close: break
            }
        }
        return low <= high ? Int((low + high) / 2) : nil
    }

    private static func word(_ glyphs: [ShaperGlyph], count: Int, isRightToLeft: Bool) -> ShapedWord {
        let starts = Set(glyphs.map(\.cluster)).sorted()
        var clusters: [Range<Int>] = []
        var number: [Int: Int] = [:]
        for (index, start) in starts.enumerated() {
            number[start] = index
            clusters.append((index == 0 ? 0 : start)..<(index + 1 < starts.count ? starts[index + 1] : count))
        }
        let drawn = glyphs.map {
            ShapedWord.Glyph(id: $0.id, x: $0.x, y: $0.y, advance: $0.advance, cluster: number[$0.cluster] ?? 0)
        }
        return ShapedWord(clusters: clusters, glyphs: isRightToLeft ? drawn.reversed() : drawn)
    }
}
