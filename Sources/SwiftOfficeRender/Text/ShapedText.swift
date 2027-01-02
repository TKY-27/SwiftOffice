import Foundation

/// What a piece of text needs to know about the line around it.
package struct TextContext: Sendable {
    /// The piece runs from right to left, whatever its characters are.
    package var isRightToLeft = false
    /// Characters beside the piece, which decide how its outer letters connect.
    package var before: Unicode.Scalar?
    package var after: Unicode.Scalar?

    package init(isRightToLeft: Bool = false, before: Character? = nil, after: Character? = nil) {
        self.isRightToLeft = isRightToLeft
        self.before = before.flatMap(Self.connectingScalar)
        self.after = after?.unicodeScalars.first
    }

    /// Marks do not stand between letters, joiners do.
    private static func connectingScalar(_ character: Character) -> Unicode.Scalar? {
        character.unicodeScalars.last { ArabicJoiningType($0) != .transparent }
    }
}

/// A word drawn with the glyphs of one font.
struct ShapedRun: Sendable {
    let word: ShapedWord
    let face: SFNTFontFace
    let fontKey: String
    let isCursive: Bool
}

/// Text that is drawn character by character, or a word that has to be shaped.
struct TextPiece {
    let characters: ArraySlice<Character>
    /// Composed characters of a shaped word, and the index in `characters` that each of them belongs to.
    var scalars: [Unicode.Scalar] = []
    var owners: [Int] = []
    var run: ShapedRun?
}

/// Characters of a word that one font draws, or that no font can shape.
struct ShapedPart: Sendable {
    let characters: Range<Int>
    let run: ShapedRun?
}

/// Shaped words by their text and surroundings. Pages repeat words, and layout and painting ask for each of them.
final class ShapedRunCache: @unchecked Sendable {
    struct Key: Hashable {
        let text: [Unicode.Scalar]
        let connectsBefore: Bool
        let connectsAfter: Bool
        let language: UInt32?
    }

    private let lock = NSLock()
    private var words: [Key: [ShapedPart]] = [:]

    func value(for key: Key, _ make: () -> [ShapedPart]) -> [ShapedPart] {
        lock.lock()
        let known = words[key]
        lock.unlock()
        if let known { return known }
        let made = make()
        lock.lock()
        defer { lock.unlock() }
        if words.count >= 8_192 { words.removeAll(keepingCapacity: true) }
        words[key] = made
        return made
    }
}

extension OfficeTextFont {
    /// Advances in points of all characters, the ones that painting uses. A letter that shares its glyph with the ones
    /// before it has none.
    package func advances(
        of text: String, context: TextContext = TextContext(), style: TextStyle, fontSize: Double, fontScale: Double = 1
    ) -> [Double] {
        let baseSize = (style.baselineOffsetPercent ?? 0) == 0 ? fontSize : fontSize * Self.raisedTextScale
        let charScale = style.characterScale ?? 1
        let tracking = (style.characterSpacing ?? 0) * fontScale
        if let asciiResult = asciiAdvances(of: text, baseSize: baseSize, charScale: charScale, tracking: tracking) {
            return asciiResult
        }
        guard ShapingScript.isNeeded(in: text) else {
            var out: [Double] = []
            out.reserveCapacity(text.utf8.count)
            for ch in text {
                out.append(Self.advanceWidth(
                    factor: advanceFactor(ch), baseSize: baseSize, charScale: charScale, tracking: tracking
                ))
            }
            return out
        }
        let size = baseSize * charScale
        var result: [Double] = []
        for piece in pieces(of: Array(text), context: context, language: style.language) {
            guard let run = piece.run else {
                result += piece.characters.map { advance($0, style: style, fontSize: fontSize, fontScale: fontScale) }
                continue
            }
            var widths = Array(repeating: 0.0, count: piece.characters.count)
            let scale = size / Double(run.face.unitsPerEm)
            for glyph in run.word.glyphs {
                widths[piece.owners[run.word.clusters[glyph.cluster].lowerBound]] += Double(glyph.advance) * scale
            }
            for cluster in run.word.clusters {
                widths[piece.owners[cluster.lowerBound]] += addedAdvance(in: run) * size + (run.isCursive ? 0 : tracking)
            }
            result += widths
        }
        return result
    }

    private func asciiAdvances(
        of text: String, baseSize: Double, charScale: Double, tracking: Double
    ) -> [Double]? {
        var copy = text
        return copy.withUTF8 { buf -> [Double]? in
            let count = buf.count
            var out: [Double] = []
            out.reserveCapacity(count)
            for i in 0..<count {
                let b = buf[i]
                guard b >= 0x20 && b <= 0x7E else { return nil }
                let factor = latinAdvances[Int(b - 0x20)]
                guard !factor.isNaN else { return nil }
                out.append(Self.advanceWidth(
                    factor: factor, baseSize: baseSize, charScale: charScale, tracking: tracking
                ))
            }
            return out
        }
    }

    /// Text cut where another font draws it: the font of each shaped word, or `nil` for the text between them.
    func faces(of text: String, language: String?) -> [(text: String, face: SFNTFontFace?)] {
        guard ShapingScript.isNeeded(in: text) else { return [(text, nil)] }
        return pieces(of: Array(text), context: TextContext(), language: language).map { (String($0.characters), $0.run?.face) }
    }

    /// Advance in em that imitated bold adds to every cluster.
    func addedAdvance(in run: ShapedRun) -> Double { isBold && !run.face.isBoldFace ? Self.syntheticBoldAdvance : 0 }

    /// Cuts text into words to shape and everything between them, in reading order.
    func pieces(of characters: [Character], context: TextContext, language: String?) -> [TextPiece] {
        let tag = ShapingScript.languageTag(language)
        var pieces: [TextPiece] = []
        var plainStart = 0
        var index = 0
        func addPlain(upTo end: Int) {
            if plainStart < end { pieces.append(TextPiece(characters: characters[plainStart..<end])) }
        }
        while index < characters.count {
            guard case (var scalars, let script)? = Self.shapedScalars(of: characters[index]) else { index += 1; continue }
            var owners = scalars.map { _ in 0 }
            var end = index + 1
            while script != .marked, end < characters.count, scalars.count < TextShaper.longestWord,
                  let next = Self.shapedScalars(of: characters[end]), next.script == script {
                scalars += next.scalars
                owners += next.scalars.map { _ in end - index }
                end += 1
            }
            let before = index > 0 ? TextContext(before: characters[index - 1]).before : context.before
            let after = end < characters.count ? characters[end].unicodeScalars.first : context.after
            let key = ShapedRunCache.Key(
                text: scalars, connectsBefore: before.map(ArabicJoiningType.joinsNext) ?? false,
                connectsAfter: after.map(ArabicJoiningType.joinsPrevious) ?? false, language: tag
            )
            let word = ShapingWord(scalars: scalars, owners: owners, script: script, language: tag, before: before, after: after)
            for part in shapedRuns.value(for: key, { shape(word) }) {
                guard let run = part.run else { continue }
                addPlain(upTo: index + part.characters.lowerBound)
                let own = word.part(part.characters)
                plainStart = index + part.characters.upperBound
                pieces.append(TextPiece(
                    characters: characters[(index + part.characters.lowerBound)..<plainStart], scalars: own.scalars, owners: own.owners,
                    run: run
                ))
            }
            index = end
        }
        addPlain(upTo: characters.count)
        return pieces
    }

    /// The composed scalars of a character that has to be shaped.
    private static func shapedScalars(of character: Character) -> (scalars: [Unicode.Scalar], script: ShapingScript)? {
        guard character.unicodeScalars.contains(where: { ShapingScript($0.value) != nil }) else { return nil }
        // One character may have any number of marks. Nobody sees more than the first ones; Unicode's Stream-Safe Text
        // Format allows 30.
        let drawn = String(String.UnicodeScalarView(character.unicodeScalars.prefix(TextShaper.longestWord)))
        let scalars = Array(drawn.precomposedStringWithCanonicalMapping.unicodeScalars)
        let scripts = scalars.compactMap { ShapingScript($0.value) }
        guard let script = scripts.first(where: { $0 != .marked }) ?? scripts.first else { return nil }
        return (scalars, script)
    }

    /// The word in the font that the text asks for. What that font lacks comes from the next one that has it.
    private func shape(_ word: ShapingWord) -> [ShapedPart] {
        let faces = OfficeFontRegistry.shared.faces(
            for: word.script, family: word.script == .marked ? latinFamily : complexFamily, bold: isBold, italic: isItalic,
            usesSystemFonts: usesSystemFonts
        )
        return shape(word, from: 0, faces: faces[...])
    }

    private func shape(_ word: ShapingWord, from start: Int, faces: ArraySlice<SFNTFontFace>) -> [ShapedPart] {
        let count = (word.owners.last ?? 0) + 1
        func part(_ run: ShapedRun?) -> [ShapedPart] { [ShapedPart(characters: start..<(start + count), run: run)] }
        guard let face = faces.first else { return part(nil) }
        if let run = run(word, face: face) { return part(run) }
        let missing = TextShaper.missing(word.scalars, owners: word.owners, in: face, script: word.script)
        guard !missing.isEmpty, missing.count < count else { return shape(word, from: start, faces: faces.dropFirst()) }
        var parts: [ShapedPart] = []
        var index = 0
        while index < count {
            let isMissing = missing.contains(index)
            let end = (index..<count).first { missing.contains($0) != isMissing } ?? count
            parts += shape(word.part(index..<end), from: start + index, faces: isMissing ? faces.dropFirst() : faces.prefix(1))
            index = end
        }
        return parts
    }

    private func run(_ word: ShapingWord, face: SFNTFontFace) -> ShapedRun? {
        TextShaper.shape(
            word.scalars, face: face, script: word.script, language: word.language, before: word.before, after: word.after
        ).map { ShapedRun(word: $0, face: face, fontKey: OfficeFontRegistry.faceIdentityKey(face), isCursive: word.script.isCursive) }
    }

    /// A word of Latin, Greek or Cyrillic letters with the pairs, ligatures and forms of its language that its font has.
    /// `nil` where they change nothing.
    ///
    /// Lines are broken as if they had none, as Office does, so what draws the word has to keep the width of its letters.
    func kernedWord(_ scalars: [Unicode.Scalar], script: ShapingScript, language: String?) -> ShapedRun? {
        guard let face = latinFace, scalars.count <= TextShaper.longestWord else { return nil }
        let word = ShapingWord(
            scalars: scalars, owners: Array(scalars.indices), script: script, language: ShapingScript.languageTag(language), before: nil,
            after: nil
        )
        let key = ShapedRunCache.Key(text: scalars, connectsBefore: false, connectsAfter: false, language: word.language)
        return shapedRuns.value(for: key) {
            guard let run = run(word, face: face) else { return [] }
            let isPlain = run.word.glyphs.count == scalars.count && zip(run.word.glyphs, scalars).allSatisfy { glyph, scalar in
                glyph.x == 0 && glyph.y == 0 && glyph.id == face.glyphID(for: scalar.value)
                    && glyph.advance == face.advanceWidth(for: glyph.id)
            }
            return isPlain ? [] : [ShapedPart(characters: scalars.indices, run: run)]
        }.first?.run
    }
}

/// Letters of one script without anything between them.
private struct ShapingWord {
    let scalars: [Unicode.Scalar]
    /// The character that each scalar belongs to, counted from the start of the word.
    let owners: [Int]
    let script: ShapingScript
    let language: UInt32?
    /// Beside the word, which decides how its outer letters connect.
    let before: Unicode.Scalar?
    let after: Unicode.Scalar?

    func part(_ characters: Range<Int>) -> ShapingWord {
        let start = owners.firstIndex { $0 >= characters.lowerBound } ?? owners.count
        let end = owners.firstIndex { $0 >= characters.upperBound } ?? owners.count
        return ShapingWord(
            scalars: Array(scalars[start..<end]), owners: owners[start..<end].map { $0 - characters.lowerBound }, script: script,
            language: language, before: start > 0 ? scalars[..<start].last { ArabicJoiningType($0) != .transparent } : before,
            after: end < scalars.count ? scalars[end] : after
        )
    }
}

extension ArabicJoiningType {
    static func joinsNext(_ scalar: Unicode.Scalar) -> Bool { ArabicJoiningType(scalar).joinsNext }
    static func joinsPrevious(_ scalar: Unicode.Scalar) -> Bool { ArabicJoiningType(scalar).joinsPrevious }
}

/// Scripts that Office formats with the complex script font, size and weight of a run.
package enum ComplexScript {
    package static func isPresent(in text: String) -> Bool {
        ShapingScript.isNeeded(in: text) && text.unicodeScalars.contains { isLetter($0) }
    }

    package static func contains(_ character: Character) -> Bool { character.unicodeScalars.contains(where: isLetter) }

    private static func isLetter(_ scalar: Unicode.Scalar) -> Bool {
        ShapingScript(scalar.value).map { $0 != .marked } ?? false
    }
}

// MARK: - Lines in visual order

extension TextRun {
    /// The runs of a paragraph, cut where the direction changes. Lines are broken afterwards, so a number or a hyphen
    /// goes the same way wherever in a line it ends up (UAX #9). Text that only goes from left to right stays as it is.
    /// Signs of a second font, such as an arrow in Wingdings among letters in Arial, become runs in that font.
    package static func directed(_ runs: [TextRun], isRightToLeft: Bool) -> [TextRun] {
        let runs = runs.flatMap(\.withSignsApart)
        guard !runs.contains(where: { $0.style.bidiLevel != nil }),
              let levels = BidirectionalText.levels(
                  of: runs.map { ($0.plainText, $0.style.isRightToLeft == true) }, isRightToLeft: isRightToLeft
              ) else { return runs }
        return zip(runs, levels).flatMap { run, levels in run.cut(at: levels[...]) }
    }

    /// The run in pieces of one level each; `levels` has one for every character.
    package func cut(at levels: ArraySlice<UInt8>) -> [TextRun] {
        cut(at: levels) { $0.bidiLevel = $1 }
    }

    private var withSignsApart: [TextRun] {
        guard let font = style.fonts.symbol, SymbolFont.isPictureFont(font), !SymbolFont.isPictureFont(style.fonts.latin) else {
            return [self]
        }
        let isSign = plainText.map { character in character.unicodeScalars.allSatisfy { (0xF000...0xF0FF).contains($0.value) } }
        guard isSign.contains(true) else { return [self] }
        return cut(at: isSign[...]) { if $1 { $0.fonts.latin = font } }
    }

    private func cut<Mark: Equatable>(at marks: ArraySlice<Mark>, style: (inout TextStyle, Mark) -> Void) -> [TextRun] {
        var parts: [(text: String, mark: Mark)] = []
        for (character, mark) in zip(plainText, marks) {
            if parts.last?.mark == mark {
                parts[parts.count - 1].text.append(character)
            } else {
                parts.append((String(character), mark))
            }
        }
        return parts.map { part in
            var run = self
            style(&run.style, part.mark)
            if parts.count > 1 { run.content = .text(part.text) }
            return run
        }
    }
}

extension BidirectionalText {
    /// The level of every character of a paragraph, given as its runs, or `nil` if all of it goes from left to right.
    package static func levels(of runs: [(text: String, isMarked: Bool)], isRightToLeft: Bool) -> [[UInt8]]? {
        guard isRightToLeft || runs.contains(where: { $0.isMarked || needsReordering($0.text) }) else { return nil }
        var scalars: [Unicode.Scalar] = []
        var classes: [BidiClass] = []
        // Position in `scalars` where each character starts.
        var starts: [[Int]] = []
        var isEmbedded = false
        func direct(_ control: Unicode.Scalar) {
            scalars.append(control)
            classes.append(BidiClass(control))
        }
        for run in runs {
            // Word marks right-to-left runs, whose spaces and signs go with them. In a paragraph of the other direction
            // they are a unit; in one of their own, a run of signs alone is kept from joining the Latin text beside it.
            let isUnit = run.isMarked && !isRightToLeft
            let isSign = run.isMarked && isRightToLeft && !run.text.contains { $0.isLetter || $0.isNumber }
            if isUnit != isEmbedded { direct(isUnit ? "\u{202B}" : "\u{202C}") }
            isEmbedded = isUnit
            var runStarts: [Int] = []
            for character in run.text {
                runStarts.append(scalars.count)
                for scalar in character.unicodeScalars {
                    // A line break does not end the paragraph.
                    let type = character.isNewline ? .WS : BidiClass(scalar)
                    scalars.append(scalar)
                    classes.append(isSign && (type == .ON || type == .WS) ? .R : type)
                }
            }
            starts.append(runStarts)
        }
        let levels = levels(of: classes, scalars: scalars, paragraphLevel: isRightToLeft ? 1 : 0)
        return starts.map { $0.map { levels[$0] } }
    }

    package static func needsReordering(_ text: String) -> Bool {
        text.utf8.contains { $0 >= 0xD6 } && text.unicodeScalars.contains { isTrigger($0.value) }
    }
}

extension KinsokuLaidOutLine {
    /// The spans from left to right.
    package var visualSpans: [KinsokuStyledSpan] { Self.visualSpans(of: spans, isRightToLeft: isRightToLeft) }
    package var visualBullet: [KinsokuStyledSpan] { Self.visualSpans(of: bullet, isRightToLeft: isRightToLeft) }

    /// Not all of the text goes from left to right.
    package var isReordered: Bool { Self.isReordered(spans, isRightToLeft: isRightToLeft) }

    private static func isReordered(_ spans: [KinsokuStyledSpan], isRightToLeft: Bool) -> Bool {
        isRightToLeft || spans.contains { ($0.style.bidiLevel ?? 0) > 0 }
    }

    private static func visualSpans(of spans: [KinsokuStyledSpan], isRightToLeft: Bool) -> [KinsokuStyledSpan] {
        guard isReordered(spans, isRightToLeft: isRightToLeft) else { return spans }
        let levels = spans.map { $0.style.bidiLevel ?? 0 }
        return BidirectionalText.visualOrder(of: levels).map { index in
            var span = spans[index]
            span.context = TextContext(
                isRightToLeft: !levels[index].isMultiple(of: 2),
                before: index > 0 ? spans[index - 1].text.last : nil,
                after: index + 1 < spans.count ? spans[index + 1].text.first : nil
            )
            return span
        }
    }
}

extension KinsokuStyledSpan {
    /// A span with wider or narrower characters as one with the characters of the font, for a painter that stretches it.
    var unstretched: (span: KinsokuStyledSpan, scale: Double)? {
        guard let scale = style.characterScale, scale != 1, scale > 0 else { return nil }
        var span = self
        span.style.characterScale = nil
        span.style.characterSpacing = style.characterSpacing.map { $0 / scale }
        span.widthPoints /= scale
        span.extraAdvances = extraAdvances.map { $0 / scale }
        return (span, scale)
    }

    /// The span cut beside every character that a justified line adds space to, from left to right.
    var pieces: [(text: String, context: TextContext, extraAdvance: Double)] {
        guard extraAdvances.contains(where: { $0 > 0 }) else { return [(text, context, 0)] }
        let last = extraAdvances.last ?? 0
        var pieces: [(text: String, context: TextContext, extraAdvance: Double)] = []
        var part = ""
        var start = context
        func add(_ extra: Double, next: Character?) {
            var own = start
            if let next { own.after = next.unicodeScalars.first }
            pieces.append((part, own, extra))
            start.before = TextContext(before: part.last).before
            part = ""
        }
        let characters = Array(text)
        for (index, extra) in extraAdvances.enumerated() where index < characters.count {
            part.append(characters[index])
            if extra > 0 { add(extra, next: index + 1 < characters.count ? characters[index + 1] : nil) }
        }
        if !part.isEmpty { add(0, next: nil) }
        guard context.isRightToLeft else { return pieces }
        // The space behind a piece is on its left, which is behind the piece that comes next in the text.
        let extras = pieces.map(\.extraAdvance)
        pieces.reverse()
        for index in pieces.indices { pieces[index].extraAdvance = index + 1 < extras.count ? extras[extras.count - 2 - index] : 0 }
        return last > 0 ? [("", context, last)] + pieces : pieces
    }

    /// Cannot be drawn one character after the other from left to right.
    var needsShaping: Bool { context.isRightToLeft || ShapingScript.isNeeded(in: text) }
}
